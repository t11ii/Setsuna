use std::{env, fs, path::PathBuf};

fn main() {
    let windows = env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows");
    let macos = env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos");
    let msvc = env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc");
    println!("cargo:rustc-check-cfg=cfg(mupdf_backend)");
    println!("cargo:rerun-if-env-changed=SUMIPDF_MUPDF_DIR");
    println!("cargo:rerun-if-changed=src/mupdf_bridge.c");
    if let Some(dir) = env::var_os("SUMIPDF_MUPDF_DIR") {
        let dir = PathBuf::from(dir);
        let lib = if msvc {
            dir.join("platform/win32/x64/Release")
        } else {
            dir.join("build/release")
        };
        let libraries = if msvc {
            ["libmupdf", "libthirdparty", "libresources"].as_slice()
        } else {
            ["mupdf", "mupdf-third"].as_slice()
        };
        let header = dir.join("include/mupdf/fitz/version.h");
        println!("cargo:rerun-if-changed={}", header.display());
        println!("cargo:rustc-cfg=mupdf_backend");
        cc::Build::new()
            .include(dir.join("include"))
            .file("src/mupdf_bridge.c")
            .compile("sumi_mupdf");
        println!("cargo:rustc-link-search=native={}", lib.display());
        for name in libraries {
            let file = lib.join(if msvc {
                format!("{name}.lib")
            } else {
                format!("lib{name}.a")
            });
            assert!(
                file.is_file(),
                "MuPDF library missing at {}",
                file.display()
            );
            println!("cargo:rerun-if-changed={}", file.display());
            println!("cargo:rustc-link-lib=static={name}");
        }
        if msvc {
            println!("cargo:rustc-link-lib=advapi32");
        } else if macos {
            println!("cargo:rustc-link-lib=c++");
        } else {
            println!("cargo:rustc-link-lib=stdc++");
        }
    } else if windows {
        panic!("Set SUMIPDF_MUPDF_DIR to the prepared MuPDF directory. See README.md.");
    }
    if macos {
        let mut native = cc::Build::new();
        native
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .include("src/macos");
        native.file("src/macos/name_mask.m");
        if env::var_os("SUMIPDF_MUPDF_DIR").is_some() {
            for file in [
                "identity.m",
                "detached_cms.m",
                "credentials.m",
                "canvas.m",
                "window.m",
                "app.m",
            ] {
                native.file(format!("src/macos/{file}"));
            }
            native.define(
                "SUMI_VERSION",
                Some(concat!("\"", env!("CARGO_PKG_VERSION"), "\"")),
            );
        }
        native.compile("sumi_appkit");
        println!("cargo:rerun-if-changed=src/macos");
        for framework in [
            "AppKit",
            "Foundation",
            "Security",
            "CoreFoundation",
            "CoreGraphics",
            "CoreText",
            "UniformTypeIdentifiers",
            "QuartzCore",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }
    println!("cargo:rerun-if-changed=Cargo.toml");
    println!("cargo:rerun-if-changed=assets/app.manifest");
    println!("cargo:rerun-if-changed=assets/app.rc");
    println!("cargo:rerun-if-changed=assets/Setsuna.ico");
    if !windows {
        return;
    }
    if msvc {
        // app.rc already supplies the executable's manifest.
        println!("cargo:rustc-link-arg-bin=Setsuna=/MANIFEST:NO");
    }
    let out_dir = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo build output directory"));
    let (major, minor, patch, version) = (
        env!("CARGO_PKG_VERSION_MAJOR"),
        env!("CARGO_PKG_VERSION_MINOR"),
        env!("CARGO_PKG_VERSION_PATCH"),
        env!("CARGO_PKG_VERSION"),
    );
    fs::write(
        out_dir.join("sumiVersion.h"),
        format!(
            "#define SUMIPDF_VERSION {major},{minor},{patch},0\n#define SUMIPDF_VERSION_TEXT \"{version}\\0\"\n"
        ),
    )
    .expect("write Windows resource version");
    embed_resource::compile_for(
        "assets/app.rc",
        ["Setsuna"],
        embed_resource::ParamsIncludeDirs([out_dir.as_os_str()]),
    )
    .manifest_required()
    .expect("compile Windows resources");
}
