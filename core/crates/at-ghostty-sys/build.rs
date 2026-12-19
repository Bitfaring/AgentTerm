//! Links libghostty-vt and generates its bindings from the headers of the same build.
//!
//! The library is built by `scripts/build-libghostty-vt.sh` (Zig) into
//! `core/third_party/libghostty-vt/<version>`; `LIBGHOSTTY_VT_DIR` points elsewhere.

use std::env;
use std::path::PathBuf;

const VERSION: &str = "1.1.0";

fn main() {
    println!("cargo:rerun-if-env-changed=LIBGHOSTTY_VT_DIR");
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("set by cargo"));
    let dir = env::var_os("LIBGHOSTTY_VT_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            manifest
                .join("../../third_party/libghostty-vt")
                .join(VERSION)
        });
    let header = dir.join("include/ghostty/vt.h");
    assert!(
        header.exists(),
        "libghostty-vt {VERSION} not found in {}: run scripts/build-libghostty-vt.sh",
        dir.display()
    );
    println!("cargo:rerun-if-changed={}", header.display());

    // The install folder also holds the shared library, which the linker may prefer: give it a
    // folder that holds only the static one, so every binary carries the emulator inside it.
    let static_dir = PathBuf::from(env::var("OUT_DIR").expect("set by cargo")).join("static");
    std::fs::create_dir_all(&static_dir).expect("create the static library folder");
    let archive = dir.join("lib/libghostty-vt.a");
    println!("cargo:rerun-if-changed={}", archive.display());
    std::fs::copy(&archive, static_dir.join("libghostty-vt.a")).expect("copy libghostty-vt.a");
    println!("cargo:rustc-link-search=native={}", static_dir.display());
    println!("cargo:rustc-link-lib=static=ghostty-vt");

    let bindings = bindgen::Builder::default()
        .header(header.to_string_lossy())
        .clang_arg(format!("-I{}", dir.join("include").display()))
        .allowlist_function("ghostty_.*")
        .allowlist_type("Ghostty.*")
        .allowlist_var("GHOSTTY_.*")
        .default_enum_style(bindgen::EnumVariation::ModuleConsts)
        .prepend_enum_name(false)
        .layout_tests(true)
        .derive_default(true)
        .generate()
        .expect("bindgen failed on vt.h");
    let out = PathBuf::from(env::var("OUT_DIR").expect("set by cargo")).join("bindings.rs");
    bindings.write_to_file(out).expect("write bindings");
}
