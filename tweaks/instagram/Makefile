TARGET := iphone:clang:16.5:15.0
ARCHS := arm64

REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
THEOS := $(REPO_ROOT)/.tooling/theos
THEOS_OBJ_DIR_NAME := obj

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME := NoSocialsInstagram
NoSocialsInstagram_FILES := NoSocialsInstagram.m ../../shared/src/NSRuntime.m
NoSocialsInstagram_FRAMEWORKS := Foundation UIKit CoreGraphics
NoSocialsInstagram_CFLAGS := -fobjc-arc -Wall -Wextra -Wno-unused-parameter -I../../shared/include
NoSocialsInstagram_LDFLAGS := -install_name @executable_path/Frameworks/NoSocialsInstagram.dylib

include $(THEOS_MAKE_PATH)/library.mk

# Theos puts objects/stamps for ../../shared sources outside .theos/obj.
after-all::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
after-clean::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
