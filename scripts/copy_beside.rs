// Included by build scripts: puts a library beside the programs and tests that load it.

use std::{env, fs, path::Path};

pub fn copy(file: &Path) {
    println!("cargo::rerun-if-changed={}", file.display());
    let name = file.file_name().unwrap();
    if !file.exists() {
        println!(
            "cargo::error={} is missing: run scripts\\fetch-native.ps1 once",
            name.to_string_lossy()
        );
        return;
    }
    // OUT_DIR is somewhere under target/<profile>/build. Programs run from target/<profile>.
    let out = env::var("OUT_DIR").unwrap();
    let profile = Path::new(&out)
        .ancestors()
        .find(|folder| folder.file_name().is_some_and(|name| name == "build"))
        .and_then(Path::parent)
        .expect("OUT_DIR is inside a build folder");
    let target = profile.join(name);
    // A running program holds the library open; the same file need not be written again.
    let same = fs::read(file)
        .ok()
        .zip(fs::read(&target).ok())
        .is_some_and(|(a, b)| a == b);
    if !same && let Err(error) = fs::copy(file, &target) {
        println!("cargo::error={}: {error}", target.display());
    }
}
