// Compiles the iPhone app's real-time C (the ring, the renderer, the sound processor) into this library, from where
// it lives. Nothing is copied: both apps build the same files.
use std::path::PathBuf;

fn main() {
    let shared = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Packages/BoomEngine/Sources/CBoomAudio");
    let shared = shared.canonicalize().expect("the shared C folder (Packages/BoomEngine/Sources/CBoomAudio) is missing");
    // cl and clang-cl cannot open the `\\?\` paths `canonicalize` gives on Windows.
    #[cfg(windows)]
    let shared = PathBuf::from(shared.to_string_lossy().trim_start_matches(r"\\?\"));
    let files = ["BoomRing.c", "BoomRenderer.c", "BoomDSP.c", "BoomHRIR.c", "BoomEqualizer.c", "BoomAmplifier.c", "BoomLoudness.c", "BoomSeparation.c"];

    let mut build = cc::Build::new();
    build.include(shared.join("include")).include(&shared).std("c11").warnings(true);
    for file in files {
        build.file(shared.join(file));
    }
    for_windows(&mut build);
    // The sound processor's arithmetic is the same on both platforms; release builds are optimised either way.
    build.opt_level(3);
    build.file("src/layout.c");
    build.compile("boomaudio");

    // The check that tests/torn_voice.rs calls. Nothing in the library does, so the linker leaves it out of the app.
    let check = shared.join("../../Tests/CTornVoice");
    let mut torn = cc::Build::new();
    torn.include(shared.join("include")).include(check.join("include")).file(check.join("TornVoice.c")).std("c11").opt_level(3);
    for_windows(&mut torn);
    torn.compile("tornvoice");
    println!("cargo:rerun-if-changed={}", check.display());

    println!("cargo:rerun-if-changed={}", shared.join("include").display());
    for file in files.iter().chain(["BoomHRIR.h", "BoomEqualizer.h", "BoomAmplifier.h", "BoomLoudness.h", "BoomSeparation.h", "BoomSeparationFilters.h"].iter()) {
        println!("cargo:rerun-if-changed={}", shared.join(file).display());
    }
    for header in ["BoomDSP.h", "BoomRenderer.h", "BoomRing.h", "BoomSound.h"] {
        println!("cargo:rerun-if-changed={}", shared.join("include").join(header).display());
    }
    println!("cargo:rerun-if-changed=src/layout.c");

    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        println!("cargo:rustc-link-lib=aaudio");
        println!("cargo:rustc-link-lib=log");
    }
}

/// Microsoft's own compiler has neither C11 atomics nor the vector types these files use; clang-cl has both.
fn for_windows(build: &mut cc::Build) {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        build.compiler("clang-cl").define("_USE_MATH_DEFINES", None);
    }
}
