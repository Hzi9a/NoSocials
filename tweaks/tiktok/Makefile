TARGET := iphone:clang:16.5:15.0
ARCHS := arm64

REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
THEOS := $(REPO_ROOT)/.tooling/theos
THEOS_OBJ_DIR_NAME := obj

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME := NoSocialsTikTok
NoSocialsTikTok_FILES := NoSocialsTikTok.m ../../shared/src/NSRuntime.m
NoSocialsTikTok_FRAMEWORKS := Foundation UIKit
NoSocialsTikTok_CFLAGS := -fobjc-arc -Wall -Wextra -Wno-unused-parameter -I../../shared/include
NoSocialsTikTok_LDFLAGS := -install_name @executable_path/Frameworks/NoSocialsTikTok.dylib

include $(THEOS_MAKE_PATH)/library.mk

# Theos puts objects/stamps for ../../shared sources outside .theos/obj.
after-all::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
after-clean::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
