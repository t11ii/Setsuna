use crate::{
    appearance::Artwork,
    highlight::{self, Mark},
    pdfseal,
    wincrypto::SigningCertificate,
};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};

pub(super) enum Destination<'a> {
    Chosen(&'a Path),
    BesideOriginal(&'a Path),
}

pub(super) struct Appearance {
    pub target: pdfseal::Target,
    pub watermark: Option<Arc<[u8]>>,
    pub signature_image: Option<Arc<[u8]>>,
}

#[cfg(test)]
#[path = "save_tests.rs"]
mod tests;

pub(super) fn copy(
    source: &crate::winpdf::SigningSource,
    marks: &[Mark],
    signature: Option<(&SigningCertificate, Option<&Appearance>)>,
    destination: Destination<'_>,
) -> Result<PathBuf, String> {
    let mut bytes = source.read_bytes()?;
    if !marks.is_empty() {
        bytes = highlight::annotate(bytes, marks)?;
    }
    if let Some((cert, appearance)) = signature {
        bytes = match appearance {
            Some(a) => pdfseal::sign_visible(
                bytes,
                &a.target,
                &cert.display_name()?,
                Artwork {
                    watermark: a.watermark.as_deref(),
                    signature_image: a.signature_image.as_deref(),
                },
                |left, right| cert.sign_detached(left, right),
            )?,
            None => pdfseal::sign_pdf(bytes, |left, right| cert.sign_detached(left, right))?,
        };
    }
    match destination {
        Destination::Chosen(path) => {
            crate::write_new(path, &bytes)?;
            Ok(path.to_owned())
        }
        Destination::BesideOriginal(source) => crate::quick_sign::save_beside(source, &bytes)
            .map_err(|e| format!("{e}\n\nPress Ctrl+S to choose another location.")),
    }
}
