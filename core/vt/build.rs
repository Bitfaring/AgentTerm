//! Finds libghostty-vt. AGENTTERM_GHOSTTY_VT names a folder that holds `lib` (and `bin` on
//! Windows); without it, the one scripts/fetch-native.ps1 downloaded is used.

use std::{
    env,
    path::{Path, PathBuf},
};

#[path = "../../scripts/copy_beside.rs"]
mod copy_beside;

fn main() {
    println!("cargo::rerun-if-env-changed=AGENTTERM_GHOSTTY_VT");
    let native = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("../../.native");
    let system = env::var("CARGO_CFG_TARGET_OS").unwrap();
    if system == "android" {
        return link_for_android(&native);
    }
    let library =
        env::var_os("AGENTTERM_GHOSTTY_VT").map_or_else(|| native.join("ghostty-vt"), PathBuf::from);
    println!(
        "cargo::rustc-link-search=native={}",
        library.join("lib").display()
    );
    println!("cargo::rustc-link-lib=dylib=ghostty-vt");
    if system == "windows" {
        copy_beside::copy(&library.join("bin/ghostty-vt.dll"));
    }
}

/// Into the app's own library: one file less to load. scripts/build-android-native.ps1 makes it.
fn link_for_android(native: &Path) {
    let folder = native
        .join("ghostty-vt-android")
        .join(env::var("CARGO_CFG_TARGET_ARCH").unwrap());
    let library = folder.join("libghostty-vt.a");
    println!("cargo::rerun-if-changed={}", library.display());
    if !library.exists() {
        println!("cargo::error=libghostty-vt.a is missing: run scripts\\build-android-native.ps1 once");
    }
    println!("cargo::rustc-link-search=native={}", folder.display());
    println!("cargo::rustc-link-lib=static=ghostty-vt");
}
