//! Finds libghostty-vt. AGENTTERM_GHOSTTY_VT names a folder that holds `lib` (and `bin` on
//! Windows); without it, the one that a script in `scripts` put into `.native` is used.

use std::{env, path::PathBuf};

#[path = "../../scripts/copy_beside.rs"]
mod copy_beside;

fn main() {
    println!("cargo::rerun-if-env-changed=AGENTTERM_GHOSTTY_VT");
    let native = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("../../.native");
    let given = env::var_os("AGENTTERM_GHOSTTY_VT").map(PathBuf::from);
    let said = |name: &str| env::var(name).unwrap_or_default();
    let system = said("CARGO_CFG_TARGET_OS");
    if system == "windows" {
        let library = given.unwrap_or_else(|| native.join("ghostty-vt"));
        println!(
            "cargo::rustc-link-search=native={}",
            library.join("lib").display()
        );
        println!("cargo::rustc-link-lib=dylib=ghostty-vt");
        return copy_beside::copy(&library.join("bin/ghostty-vt.dll"));
    }

    // Into the program itself: one file less to ship and to load.
    let simulator = if said("CARGO_CFG_TARGET_ABI") == "sim" {
        "-simulator"
    } else {
        ""
    };
    let ours = native
        .join(format!("ghostty-vt-{system}{simulator}"))
        .join(said("CARGO_CFG_TARGET_ARCH"));
    let folder = given.map_or(ours, |given| given.join("lib"));
    let library = folder.join("libghostty-vt.a");
    println!("cargo::rerun-if-changed={}", library.display());
    if !library.exists() {
        let script = if system == "android" {
            "scripts\\build-android-native.ps1"
        } else {
            "scripts/fetch-native.sh"
        };
        println!("cargo::error={} is missing: run {script} once", library.display());
    }
    println!("cargo::rustc-link-search=native={}", folder.display());
    println!("cargo::rustc-link-lib=static=ghostty-vt");
}
