# x86_64 too for the emulator of a PC: ANDROID_ARCHS=aarch64,x86_64. Only on Windows.
ANDROID_ARCHS    ?= aarch64
ANDROID_LIBRARY  := .native/ghostty-vt-android/aarch64/libghostty-vt.a
ANDROID_ACTIVITY := com.manhpham.agentterm.dev/com.manhpham.agentterm.MainActivity

ifeq ($(UNAME),Windows)
ANDROID_SDK    := $(or $(ANDROID_HOME),$(LOCALAPPDATA)\Android\Sdk)
ADB            := $(ANDROID_SDK)\platform-tools\adb.exe
GRADLEW        := set "ANDROID_HOME=$(ANDROID_SDK)" && cd client\android && .\gradlew.bat
# Not with -File, which would hand over the list as one text.
ANDROID_NATIVE := $(POWERSHELL) -Command "& scripts\build-android-native.ps1 -Architectures $(ANDROID_ARCHS)"
else
ANDROID_SDK    := $(or $(ANDROID_HOME),$(firstword $(wildcard $(HOME)/Library/Android/sdk $(HOME)/Android/Sdk)))
ADB            := $(if $(ANDROID_SDK),$(ANDROID_SDK)/platform-tools/adb,adb)
GRADLEW        := cd client/android && $(if $(ANDROID_SDK),ANDROID_HOME="$(ANDROID_SDK)") ./gradlew
# The version the app names, so that the two cannot differ.
ANDROID_NDK    := $(shell sed -n 's/^ *ndkVersion = "\(.*\)"$$/\1/p' client/android/app/build.gradle.kts)
ANDROID_NATIVE := ANDROID_NDK_HOME="$(or $(ANDROID_NDK_HOME),$(ANDROID_SDK)/ndk/$(ANDROID_NDK))" scripts/fetch-native.sh android
endif

# Builds the terminal library for Android again: after its version changed, or for another processor.
native-android:
	$(ANDROID_NATIVE)

# Only when it is not there.
$(ANDROID_LIBRARY):
	$(ANDROID_NATIVE)

build-android: $(ANDROID_LIBRARY)
	$(GRADLEW) assembleDebug

# Not signed.
release-android: $(ANDROID_LIBRARY)
	$(GRADLEW) assembleRelease

run-android: $(ANDROID_LIBRARY)
	$(GRADLEW) installDebug
	"$(ADB)" shell am start -n $(ANDROID_ACTIVITY)

lint-android: $(ANDROID_LIBRARY)
	$(GRADLEW) lintDebug

.PHONY: native-android build-android release-android run-android lint-android
