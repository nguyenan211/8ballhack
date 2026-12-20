ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = 8ballhack
8ballhack_FILES = Tweak.x
8ballhack_FRAMEWORKS = UIKit Foundation
8ballhack_CFLAGS = -fobjc-arc -std=c++17 -I$(THEOS)/include
8ballhack_LIBRARIES = substrate

export CC = clang
export CXX = clang++
export LD = ld64.lld

include $(THEOS)/makefiles/tweak.mk
