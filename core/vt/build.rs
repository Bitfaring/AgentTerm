//! Finds libghostty-vt. AGENTTERM_GHOSTTY_VT names a folder that holds `lib` (and `bin` on
//! Windows); without it, the one scripts/fetch-native.ps1 downloaded is used.

use std::{env, path::PathBuf};

#[path = "../../scripts/copy_beside.rs"]
mod copy_beside;

fn main() {
    println!("cargo::rerun-if-env-changed=AGENTTERM_GHOSTTY_VT");
    let default = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("../../.native/ghostty-vt");
    let library = env::var_os("AGENTTERM_GHOSTTY_VT").map_or(default, PathBuf::from);
    println!(
        "cargo::rustc-link-search=native={}",
        library.join("lib").display()
    );
    println!("cargo::rustc-link-lib=dylib=ghostty-vt");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        copy_beside::copy(&library.join("bin/ghostty-vt.dll"));
    }
}
