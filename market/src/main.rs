//! Builds the market: every plugin in `plugins`, as a file, and the list AgentTerm reads.
//! `.github/workflows/market.yml` puts what this makes on GitHub Pages.
//!
//!     cargo run -p agentterm-market [folder]

use std::{
    env,
    error::Error,
    fs,
    path::{Path, PathBuf},
    process::{Command, ExitCode},
};

use agentterm_plugin::Manifest;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const TARGET: &str = "wasm32-unknown-unknown";

fn main() -> ExitCode {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the workspace");
    let to = env::args_os()
        .nth(1)
        .map_or_else(|| root.join("target/market"), PathBuf::from);
    match build(root, &to) {
        Ok(count) => {
            println!("{count} plugins are in {}", to.display());
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("The market was not built: {error}");
            ExitCode::FAILURE
        }
    }
}

fn build(root: &Path, to: &Path) -> Result<usize, Box<dyn Error>> {
    let plugins = plugins(&root.join("plugins"))?;
    let built = root.join("target/plugins");
    let mut cargo = Command::new(env::var_os("CARGO").unwrap_or_else(|| "cargo".into()));
    cargo
        .current_dir(root)
        .args(["build", "--locked", "--profile=plugin"]);
    cargo.args(["--target", TARGET, "--target-dir"]).arg(&built);
    for plugin in &plugins {
        cargo.arg(format!("--package=agentterm-{}", plugin.id));
    }
    if !cargo.status()?.success() {
        return Err(format!("is the target there? `rustup target add {TARGET}`").into());
    }

    fs::create_dir_all(to)?;
    let mut listed = Vec::new();
    for plugin in &plugins {
        let name = format!("agentterm_{}.wasm", plugin.id.replace('-', "_"));
        let bytes = fs::read(built.join(TARGET).join("plugin").join(name))?;
        let entry = entry(plugin, &bytes);
        fs::write(to.join(entry["file"].as_str().unwrap_or_default()), &bytes)?;
        listed.push(entry);
    }
    let list = json!({ "plugins": listed });
    fs::write(to.join("plugins.json"), format!("{list:#}\n"))?;
    Ok(plugins.len())
}

/// Those that have a manifest, in the order of their names. What they share has none.
fn plugins(folder: &Path) -> Result<Vec<Manifest>, Box<dyn Error>> {
    let mut found = Vec::new();
    for entry in fs::read_dir(folder)? {
        let folder = entry?.path();
        let file = folder.join("plugin.json");
        if !file.is_file() {
            continue;
        }
        let manifest =
            Manifest::read(&fs::read(&file)?).map_err(|why| format!("{}: {why}", file.display()))?;
        if folder.file_name().and_then(|name| name.to_str()) != Some(manifest.id.as_str()) {
            return Err(format!("{}: a plugin's folder has its id for a name", file.display()).into());
        }
        found.push(manifest);
    }
    found.sort_by(|one, other| one.name.cmp(&other.name));
    Ok(found)
}

/// The file's name changes with what is in it: a copy kept on the way is never taken for another.
fn entry(plugin: &Manifest, bytes: &[u8]) -> Value {
    let sha256: String = Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    json!({
        "id": plugin.id,
        "name": plugin.name,
        "version": plugin.version,
        "description": plugin.description,
        "needs": plugin.needs,
        "file": format!("{}-{}-{}.wasm", plugin.id, plugin.version, &sha256[..8]),
        "sha256": sha256,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_plugin_of_the_repository_can_be_listed() {
        let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("../plugins");
        let plugins = plugins(&folder).unwrap();
        assert!(plugins.iter().any(|plugin| plugin.id == "tailscale"));
        let listed = entry(&plugins[0], b"");
        assert_eq!(listed["sha256"].as_str().map(str::len), Some(64));
        assert!(listed["file"].as_str().unwrap().ends_with("-e3b0c442.wasm"));
    }
}
