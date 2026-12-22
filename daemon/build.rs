//! Builds the plugins AgentTerm comes with, for WebAssembly, and puts them in the program.

use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

/// Another plugin is one more name, and a folder in `plugins`.
const PLUGINS: [&str; 10] = [
    "tailscale",
    "claude",
    "codex",
    "antigravity",
    "copilot",
    "files",
    "git",
    "mcp",
    "instructions",
    "hooks",
];
const TARGET: &str = "wasm32-unknown-unknown";

fn main() {
    let variable = |name: &str| PathBuf::from(env::var_os(name).unwrap());
    let root = variable("CARGO_MANIFEST_DIR").parent().unwrap().to_owned();
    // Its own: the folder of the build this is part of is locked.
    let target = root.join("target/plugins");
    for source in [
        "plugins",
        "core/plugin",
        "core/protocol",
        "Cargo.lock",
        "Cargo.toml",
    ] {
        println!("cargo::rerun-if-changed={}", root.join(source).display());
    }
    build(&root, &target);

    let files = PLUGINS.map(|name| {
        let file = target
            .join(TARGET)
            .join("plugin")
            .join(format!("agentterm_{name}.wasm"));

        assert!(file.is_file(), "{} was not built", file.display());
        format!("include_bytes!({:?})", file.to_str().unwrap())
    });
    fs::write(
        variable("OUT_DIR").join("plugins.rs"),
        format!("&[{}]", files.join(", ")),
    )
    .unwrap();
}

fn build(root: &Path, target: &Path) {
    let mut cargo = Command::new(env::var_os("CARGO").unwrap());
    cargo.args(["build", "--profile=plugin", "--target", TARGET, "--target-dir"]);
    cargo.arg(target).current_dir(root);
    for name in PLUGINS {
        cargo.arg(format!("--package=agentterm-{name}"));
    }
    // Clippy's and the outer build's own flags are not for these.
    for (name, _) in env::vars_os() {
        let is_outer = name.to_str().is_some_and(|name| {
            name.starts_with("CARGO_") && !matches!(name, "CARGO_HOME" | "CARGO_TERM_COLOR")
                || name.starts_with("RUSTC")
                || name == "RUSTFLAGS"
        });
        if is_outer {
            cargo.env_remove(name);
        }
    }
    let status = cargo.status().expect("cargo could not be run");
    assert!(
        status.success(),
        "the plugins could not be built. Is the target there? `rustup target add {TARGET}`"
    );
}
