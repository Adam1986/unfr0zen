//! Developer harness for the same in-memory builder recovery uses.
//! cargo run -p unfr0zen-core --bin nlclient -- STOCK OBJECT OUTPUT
//! --report STOCK prints what discovery finds, and any objection to the build.
use std::{io::Read, path::PathBuf};
use unfr0zen_core::nlclient::{builder, Patch};
fn main() {
    if let Err(e) = run() {
        eprintln!("{e}");
        std::process::exit(1);
    }
}
fn sections(source: &[u8]) -> &'static [unfr0zen_core::nlclient::menu::Section] {
    use unfr0zen_core::nlclient::{legacy_abi, menu::Section};
    if legacy_abi(source) {
        &Section::LEGACY
    } else {
        &Section::ALL
    }
}
fn run() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    // Offline only: input files are copies of the user's own installation.
    // Require exact reproduction of the official menu profile before building.
    if args.len() == 6 && args[0] == "--prepare-supply" {
        prepare_supply(&args[1..])?;
        return Ok(());
    }
    if args.len() == 2 && args[0] == "--report" {
        let source = std::fs::read(&args[1])?;
        let (found, objection) = unfr0zen_core::nlclient::discovery::survey(&source)?;
        println!("{}", serde_json::to_string_pretty(&serde_json::json!({"discovery": found, "objection": objection}))?);
        return Ok(());
    }
    if args.len() != 3 {
        return Err("usage: nlclient STOCK OBJECT OUTPUT | --report STOCK".into());
    }
    let source = std::fs::read(&args[0])?;
    let object = std::fs::read(&args[1])?;
    let found = builder::build(&source, &object, sections(&source))?;
    let out = PathBuf::from(&args[2]);
    std::fs::write(&out, &found.output)?;
    std::fs::write(out.with_extension("json"), serde_json::to_vec_pretty(&found.manifest)?)?;
    std::fs::write(out.with_extension("undo.gz"), &found.journal)?;
    let patch = Patch::parse(&found.journal)?;
    let mut journal = Vec::new();
    flate2::read::GzDecoder::new(found.journal.as_slice()).read_to_end(&mut journal)?;
    println!(
        "{} -> {} ({} bytes); journal {}",
        patch.stock_sha,
        patch.output_sha,
        found.output.len(),
        unfr0zen_core::shell::sha256_hex(&journal)
    );
    Ok(())
}


const REVIEWED_STOCK: &str = "d28f3e8ec232c4ef122f72ceb1028ddf480a0ad8454677bfc9e818a13cbb7c52";
const REVIEWED_INSTALLED: &str = "d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e";
const GOOGLE: &[u8] = b"http://clients3.google.com/generate_204\0";
const CLOUDFLARE: &[u8] = b"http://cp.cloudflare.com/generate_204\0\0\0";

fn cloud_variant(mut bytes: Vec<u8>, block: bool) -> Option<Vec<u8>> {
    if !block { return Some(bytes); }
    let positions: Vec<_> = bytes.windows(GOOGLE.len()).enumerate()
        .filter_map(|(i, w)| (w == GOOGLE).then_some(i)).collect();
    if positions.len() != 1 || bytes.windows(CLOUDFLARE.len()).any(|w| w == CLOUDFLARE) { return None; }
    let i = positions[0];
    bytes[i..i+CLOUDFLARE.len()].copy_from_slice(CLOUDFLARE);
    Some(bytes)
}

fn prepare_supply(args: &[std::ffi::OsString]) -> Result<(), Box<dyn std::error::Error>> {
    use unfr0zen_core::{nlclient::menu::Section, shell::sha256_hex};
    let installed = std::fs::read(&args[0])?;
    let original_journal = std::fs::read(&args[1])?;
    let normal = std::fs::read(&args[2])?;
    let managed = std::fs::read(&args[3])?;
    let dir = PathBuf::from(&args[4]);
    if sha256_hex(&installed) != REVIEWED_INSTALLED {
        return Err("unknown installed nlclient; initial pilot accepts only the reviewed 6.4-8 / v0.6.1 image".into());
    }
    let previous = Patch::parse(&original_journal)?;
    if previous.stock_sha != REVIEWED_STOCK || previous.output_sha != REVIEWED_INSTALLED {
        return Err("official undo journal does not match the reviewed executable".into());
    }
    let stock = previous.apply(&installed, true)?;
    if !previous.reproduces(&stock, &installed) { return Err("original journal roundtrip failed".into()); }
    let has = |object: &[u8], name: &[u8]| object.windows(name.len()).any(|w| w == name);
    if has(&normal, b"\0native_ot_heat_get\0") ||
        !has(&managed, b"\0native_ot_heat_get\0") ||
        !has(&managed, b"\0native_ot_supply_get\0") ||
        !has(&managed, b"\0native_ot_supply_set\0") ||
        !has(&managed, b"\0ot_managed_event\0") {
        return Err("wrong normal or managed native object".into());
    }
    // Try every official modern menu profile and optional cloud URL edit.
    // Exact byte equality guards against losing any other native modifications.
    let mut matched = Vec::new();
    for mask in 0..16 {
        let sections: Vec<_> = Section::ALL.iter().copied().enumerate()
            .filter_map(|(i, section)| ((mask & (1 << i)) != 0).then_some(section)).collect();
        let Ok(built) = builder::build(&stock, &normal, &sections) else { continue; };
        for block in [false, true] {
            if cloud_variant(built.output.clone(), block).as_ref() == Some(&installed) {
                matched.push((sections.clone(), block));
            }
        }
    }
    if matched.len() != 1 {
        return Err("cannot reproduce official native image uniquely; check the official screen build/toolchain before proceeding".into());
    }
    let (sections, block) = matched.pop().unwrap();
    let built = builder::build(&stock, &managed, &sections)?;
    let output = cloud_variant(built.output, block).ok_or("cannot preserve internet check URL")?;
    let journal = Patch::journal(&stock, &output)?;
    let patch = Patch::parse(&journal)?;
    if !patch.reproduces(&stock, &output) || patch.apply(&output, true)? != stock {
        return Err("managed patch failed roundtrip".into());
    }
    let upgrade = Patch::upgrade(&previous, Patch::parse(&journal)?)?;
    if upgrade.apply(&installed, false)? != output {
        return Err("upgrade from installed image failed verification".into());
    }
    // Refuse an existing destination so no backup or candidate is overwritten.
    std::fs::create_dir(&dir)?;
    std::fs::write(dir.join("nlclient.candidate"), &output)?;
    std::fs::write(dir.join("nlclient.undo.gz"), &journal)?;
    std::fs::write(dir.join("manifest.json"), serde_json::to_vec_pretty(&serde_json::json!({
        "stock_sha256": REVIEWED_STOCK, "original_sha256": REVIEWED_INSTALLED,
        "original_journal_sha256": sha256_hex(&original_journal),
        "candidate_sha256": sha256_hex(&output), "journal_sha256": sha256_hex(&journal),
        "menu_sections": sections.iter().map(|s| format!("{s:?}")).collect::<Vec<_>>(),
        "block_cloud": block,
        "scope": "offline candidate only; not an installable release"
    }))?)?;
    println!("Candidate prepared locally: {}", dir.display());
    Ok(())
}
