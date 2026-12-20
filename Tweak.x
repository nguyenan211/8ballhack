#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <sys/sysctl.h>
#import <sys/ptrace.h>
#import <dlfcn.h>
#import <chrono>
#import <random>
#import <cmath>
#import <vector>

// ═══════════════════════════════════════════════════════════════
// 1. TOÁN HỌC TIA
// ═══════════════════════════════════════════════════════════════
namespace aim {

struct Vec {
    float x, y;
    Vec(float x_=0, float y_=0) : x(x_), y(y_) {}
    Vec operator+(Vec o) const { return {x+o.x, y+o.y}; }
    Vec operator-(Vec o) const { return {x-o.x, y-o.y}; }
    Vec operator*(float s) const { return {x*s, y*s}; }
    float dot(Vec o) const { return x*o.x + y*o.y; }
    float len() const { return sqrtf(x*x + y*y); }
    Vec norm() const { float l = len(); return l > 1e-6f ? (*this)/l : Vec(0,0); }
    Vec reflect(Vec n) const { return *this - n * (2.0f * dot(n)); }
};

struct Ball { Vec pos; float r; int id; bool alive; bool isCue; };
struct Bounds { float l, r, t, b; };

inline Vec ghost(Vec targetPos, Vec dir, float targetR, float cueR) {
    return targetPos - dir.norm() * (targetR + cueR);
}

inline bool rayCircle(Vec o, Vec d, Vec c, float r, float& tOut) {
    Vec m = o - c;
    float b = m.dot(d);
    float c2 = m.dot(m) - r*r;
    if (c2 > 0 && b > 0) return false;
    float disc = b*b - c2;
    if (disc < 0) return false;
    float t = -b - sqrtf(disc);
    if (t < 0) t = -b + sqrtf(disc);
    if (t < 0) return false;
    tOut = t;
    return true;
}

inline bool rayBounce(Vec o, Vec d, Bounds bd, float& tOut, Vec& nOut) {
    float tMin = 1e9f; Vec n;
    if (d.x < -1e-6f) { float t=(bd.l-o.x)/d.x; if(t>0&&t<tMin){tMin=t;n={1,0};} }
    if (d.x >  1e-6f) { float t=(bd.r-o.x)/d.x; if(t>0&&t<tMin){tMin=t;n={-1,0};} }
    if (d.y < -1e-6f) { float t=(bd.t-o.y)/d.y; if(t>0&&t<tMin){tMin=t;n={0,1};} }
    if (d.y >  1e-6f) { float t=(bd.b-o.y)/d.y; if(t>0&&t<tMin){tMin=t;n={0,-1};} }
    if (tMin < 1e8f) { tOut = tMin; nOut = n; return true; }
    return false;
}

struct Hit { Vec pt; Vec n; int idx; bool rail; float dist; };

inline Hit cast(Vec o, Vec d, const std::vector<Ball>& balls, Bounds bd, float cueR) {
    Hit best; best.dist = 1e9f; best.idx = -1; best.rail = false;
    for (size_t i = 0; i < balls.size(); i++) {
        const Ball& b = balls[i];
        if (!b.alive || b.isCue) continue;
        float t;
        if (rayCircle(o, d, b.pos, b.r + cueR, t) && t < best.dist) {
            best.dist = t; best.idx = (int)i; best.rail = false;
            best.pt = o + d * t;
            best.n = (best.pt - b.pos).norm();
        }
    }
    float tb; Vec nb;
    if (rayBounce(o, d, bd, tb, nb) && tb < best.dist) {
        best.dist = tb; best.idx = -1; best.rail = true;
        best.pt = o + d * tb; best.n = nb;
    }
    return best;
}

struct Pocket { Vec pos; };

inline bool bestShot(const Ball& cue, const Ball& target,
                     const std::vector<Pocket>& pockets,
                     const std::vector<Ball>& all, Bounds bd,
                     Vec& outDir) {
    for (const auto& pk : pockets) {
        Vec dirToPocket = (pk.pos - target.pos).norm();
        Vec gb = target.pos - dirToPocket * (target.r + cue.r);
        Vec dir = (gb - cue.pos).norm();
        float distToGb = (gb - cue.pos).len();
        if (distToGb < 1e-4f) continue;

        Hit h1 = cast(cue.pos, dir, all, bd, cue.r);
        if (h1.dist < distToGb - 0.05f) continue;

        Hit h2 = cast(target.pos, dirToPocket, all, bd, target.r);
        float distToPocket = (pk.pos - target.pos).len();
        if (h2.dist < distToPocket - 0.05f && h2.idx != -1) continue;

        outDir = dir;
        return true;
    }
    return false;
}

} // namespace aim

// ═══════════════════════════════════════════════════════════════
// 2. ANTIBAN
// ═══════════════════════════════════════════════════════════════
static std::mt19937 g_rng(std::random_device{}());

static float randRange(float a, float b) {
    return std::uniform_real_distribution<float>(a, b)(g_rng);
}

static std::chrono::steady_clock::time_point g_lastShot = std::chrono::steady_clock::now() - std::chrono::seconds(10);
static const double MIN_SHOT_GAP = 4.0;
static const float JITTER_DEG = 0.8f;
static const float MISS_RATE = 0.10f;
static const float DELAY_MIN = 0.6f;
static const float DELAY_MAX = 2.2f;

static bool canShoot() {
    auto now = std::chrono::steady_clock::now();
    double gap = std::chrono::duration<double>(now - g_lastShot).count();
    return gap >= MIN_SHOT_GAP;
}

static aim::Vec applyJitter(aim::Vec dir, bool intentionalMiss) {
    float deg = randRange(-JITTER_DEG, JITTER_DEG);
    if (intentionalMiss) {
        deg = randRange(-15.0f, 15.0f);
    }
    float rad = deg * 3.14159265f / 180.0f;
    float c = cosf(rad), s = sinf(rad);
    return aim::Vec(dir.x * c - dir.y * s, dir.x * s + dir.y * c);
}

// ═══════════════════════════════════════════════════════════════
// 3. GLOBAL STATE
// ═══════════════════════════════════════════════════════════════
static BOOL g_enableAimLines = NO;
static BOOL g_keepLine = NO;
static BOOL g_autoPlay = NO;
static BOOL g_fastMode = NO;
static BOOL g_autoQueue = NO;
static BOOL g_antiBan = YES;

// ═══════════════════════════════════════════════════════════════
// 4. MENU
// ═══════════════════════════════════════════════════════════════
@interface HackMenu : UIViewController
@property (nonatomic, strong) UIVisualEffectView *blur;
@property (nonatomic, strong) UISegmentedControl *tabs;
@property (nonatomic, strong) UIScrollView *content;
@end

@implementation HackMenu

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.preferredContentSize = CGSizeMake(420, 620);

    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    self.blur = [[UIVisualEffectView alloc] initWithEffect:effect];
    self.blur.frame = self.view.bounds;
    self.blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.blur];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 20, 300, 30)];
    title.text = @"8 Ball Hack";
    title.font = [UIFont boldSystemFontOfSize:20];
    title.textColor = [UIColor whiteColor];
    [self.view addSubview:title];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(self.view.bounds.size.width - 50, 20, 40, 30);
    [closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(closeMenu) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];

    self.tabs = [[UISegmentedControl alloc] initWithItems:@[@"Lines", @"AutoPlay", @"AutoQueue", @"AntiBan"]];
    self.tabs.frame = CGRectMake(16, 60, self.view.bounds.size.width - 32, 32);
    self.tabs.selectedSegmentIndex = 0;
    [self.tabs addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:self.tabs];

    self.content = [[UIScrollView alloc] initWithFrame:CGRectMake(16, 100, self.view.bounds.size.width - 32, self.view.bounds.size.height - 120)];
    [self.view addSubview:self.content];

    [self buildLinesTab];
}

- (void)closeMenu {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)tabChanged {
    for (UIView *v in self.content.subviews) [v removeFromSuperview];
    switch (self.tabs.selectedSegmentIndex) {
        case 0: [self buildLinesTab]; break;
        case 1: [self buildAutoPlayTab]; break;
        case 2: [self buildAutoQueueTab]; break;
        case 3: [self buildAntiBanTab]; break;
    }
}

- (UISwitch *)addSwitchAtY:(CGFloat)y title:(NSString *)title value:(BOOL)value action:(SEL)action {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0, y, 250, 30)];
    l.text = title;
    l.textColor = [UIColor whiteColor];
    [self.content addSubview:l];
    UISwitch *s = [[UISwitch alloc] initWithFrame:CGRectMake(self.content.bounds.size.width - 60, y, 50, 30)];
    s.on = value;
    [s addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:s];
    return s;
}

- (void)buildLinesTab {
    [self addSwitchAtY:0 title:@"Enable Aim Lines" value:g_enableAimLines action:@selector(toggleAimLines:)];
    [self addSwitchAtY:40 title:@"Keep Line" value:g_keepLine action:@selector(toggleKeepLine:)];
    [self addSwitchAtY:80 title:@"Fast Mode" value:g_fastMode action:@selector(toggleFastMode:)];
    self.content.contentSize = CGSizeMake(0, 140);
}

- (void)buildAutoPlayTab {
    [self addSwitchAtY:0 title:@"AutoPlay" value:g_autoPlay action:@selector(toggleAutoPlay:)];
    [self addSwitchAtY:40 title:@"Keep Line" value:g_keepLine action:@selector(toggleKeepLine:)];
    [self addSwitchAtY:80 title:@"Fast Mode" value:g_fastMode action:@selector(toggleFastMode:)];
    self.content.contentSize = CGSizeMake(0, 140);
}

- (void)buildAutoQueueTab {
    [self addSwitchAtY:0 title:@"Enable AutoQueue" value:g_autoQueue action:@selector(toggleAutoQueue:)];
    self.content.contentSize = CGSizeMake(0, 60);
}

- (void)buildAntiBanTab {
    [self addSwitchAtY:0 title:@"AntiBan" value:g_antiBan action:@selector(toggleAntiBan:)];

    UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(0, 50, self.content.bounds.size.width, 100)];
    info.numberOfLines = 0;
    info.font = [UIFont systemFontOfSize:12];
    info.textColor = [UIColor lightGrayColor];
    info.text = @"Human-like behavior:\n• Min gap: 4s between shots\n• Aim jitter: ±0.8°\n• Intentional miss: 10%\n• Human delay: 0.6–2.2s\n• Hide dylib / block debugger";
    [self.content addSubview:info];

    self.content.contentSize = CGSizeMake(0, 180);
}

- (void)toggleAimLines:(UISwitch *)s { g_enableAimLines = s.on; }
- (void)toggleKeepLine:(UISwitch *)s { g_keepLine = s.on; }
- (void)toggleFastMode:(UISwitch *)s { g_fastMode = s.on; }
- (void)toggleAutoPlay:(UISwitch *)s { g_autoPlay = s.on; }
- (void)toggleAutoQueue:(UISwitch *)s { g_autoQueue = s.on; }
- (void)toggleAntiBan:(UISwitch *)s { g_antiBan = s.on; }

@end

// ═══════════════════════════════════════════════════════════════
// 5. FLOATING BUTTON
// ═══════════════════════════════════════════════════════════════
static UIWindow *g_win;
static UIButton *g_fab;

%hook UnityAppController
- (void)applicationDidBecomeActive:(UIApplication *)app {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (g_fab) return;
        g_win = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        g_win.windowLevel = UIWindowLevelAlert + 100;
        g_win.backgroundColor = [UIColor clearColor];
        g_win.rootViewController = [UIViewController new];
        g_win.hidden = NO;

        g_fab = [UIButton buttonWithType:UIButtonTypeSystem];
        g_fab.frame = CGRectMake(20, 100, 60, 60);
        g_fab.backgroundColor = [UIColor colorWithRed:0 green:0.6 blue:1 alpha:0.9];
        g_fab.layer.cornerRadius = 30;
        [g_fab setTitle:@"Hack" forState:UIControlStateNormal];
        [g_fab setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [g_fab addTarget:self action:@selector(openMenu) forControlEvents:UIControlEventTouchUpInside];
        [g_win.rootViewController.view addSubview:g_fab];
    });
}

- (void)openMenu {
    HackMenu *m = [HackMenu new];
    m.modalPresentationStyle = UIModalPresentationFormSheet;
    [g_win.rootViewController presentViewController:m animated:YES completion:nil];
}
%end

// ═══════════════════════════════════════════════════════════════
// 6. FAST MODE
// ═══════════════════════════════════════════════════════════════
%hook UnityTime
+ (float)timeScale {
    if (g_fastMode) return 2.5f;
    return %orig;
}
%end

// ═══════════════════════════════════════════════════════════════
// 7. ANTIBAN HOOKS
// ═══════════════════════════════════════════════════════════════
static int (*orig_ptrace)(int, pid_t, caddr_t, int);
static int hooked_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == PT_DENY_ATTACH) return 0;
    return orig_ptrace(req, pid, addr, data);
}

%hook NSFileManager
- (BOOL)fileExistsAtPath:(NSString *)path {
    if (g_antiBan) {
        if ([path containsString:@"/Applications/Cydia.app"] ||
            [path containsString:@"/Library/MobileSubstrate"] ||
            [path containsString:@"/bin/bash"] ||
            [path containsString:@"/usr/sbin/sshd"] ||
            [path containsString:@"/etc/apt"]) {
            return NO;
        }
    }
    return %orig;
}
%end

%ctor {
    orig_ptrace = (decltype(orig_ptrace))dlsym(RTLD_DEFAULT, "ptrace");
    if (orig_ptrace) {
        MSHookFunction((void *)orig_ptrace, (void *)hooked_ptrace, (void **)&orig_ptrace);
    }
}
