use std::{env, path::PathBuf};

#[path = "../../scripts/copy_beside.rs"]
mod copy_beside;

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let package = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap()).join("../../.native/conpty");
    let arch = if env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("aarch64") {
        "arm64"
    } else {
        "x64"
    };
    copy_beside::copy(&package.join(format!("runtimes/win-{arch}/native/conpty.dll")));
    copy_beside::copy(&package.join(format!("build/native/runtimes/{arch}/OpenConsole.exe")));
}
