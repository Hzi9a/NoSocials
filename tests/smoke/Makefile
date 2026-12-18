TARGET := iphone:clang:16.5:15.0
ARCHS := arm64

REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
THEOS := $(REPO_ROOT)/.tooling/theos
# Keep the default debug build but place the product directly in .theos/obj.
THEOS_OBJ_DIR_NAME := obj

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME := NoSocialsSmoke
NoSocialsSmoke_FRAMEWORKS := Foundation UIKit
NoSocialsSmoke_FILES := Smoke.m ../../shared/src/NSRuntime.m
NoSocialsSmoke_CFLAGS := -fobjc-arc -I../../shared/include
NoSocialsSmoke_LDFLAGS := -install_name @executable_path/Frameworks/NoSocialsSmoke.dylib

include $(THEOS_MAKE_PATH)/library.mk

# Theos puts objects/stamps for ../../shared sources outside .theos/obj.
after-all::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
after-clean::
	@rm -rf $(THEOS_PROJECT_DIR)/.theos/shared $(THEOS_PROJECT_DIR)/shared
