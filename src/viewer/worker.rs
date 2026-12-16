use crate::preferences::TabSession;
use crate::textselect::{TextDocument, TextLayout};
use crate::winpdf::{Document, Frame, SigningSource};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, Sender, channel};
use windows_sys::Win32::UI::WindowsAndMessaging::PostMessageW;

use super::READY;

pub enum Job {
    Open {
        revision: u64,
        path: PathBuf,
    },
    Restore {
        revision: u64,
        source: SigningSource,
    },
    Close,
    Render {
        revision: u64,
        ticket: u64,
        page: u32,
        area: (i32, i32),
        zoom: crate::raster_size::Zoom,
        cache_pixels: Option<u64>,
    },
}

pub struct OpenedDocument {
    pub pages: u32,
    pub source: Result<SigningSource, String>,
}

pub enum Event {
    PreviousTabs(Result<TabSession, String>),
    Find(u64, Result<super::find::Page, String>),
    Opened(u64, Result<OpenedDocument, String>),
    Painted(u64, bool, Result<Frame, String>),
    SignatureFields {
        revision: u64,
        result: Result<super::signing::Choices, String>,
    },
    Saved {
        review_page: Option<u32>,
        result: Result<PathBuf, String>,
    },
    Layout {
        revision: u64,
        page: u32,
        purpose: TextPurpose,
        result: Result<TextLayout, String>,
    },
}

#[derive(Clone, Copy)]
pub enum TextPurpose {
    Markup,
    Selection,
}

pub enum TextJob {
    Release,
    Page {
        revision: u64,
        page: u32,
        purpose: TextPurpose,
        source: SigningSource,
    },
}

struct SelectionDocument {
    revision: u64,
    document: TextDocument,
    annotation_check: Option<Result<(), String>>,
}

// Open the same file in a separate MuPDF context only when text is requested.
pub fn text_pages(hwnd: usize, jobs: Receiver<TextJob>, events: Sender<Event>) {
    let mut cache: Option<SelectionDocument> = None;
    while let Ok(first) = jobs.recv() {
        let TextJob::Page {
            revision,
            page,
            purpose,
            source,
        } = jobs.try_iter().last().unwrap_or(first)
        else {
            cache = None;
            continue;
        };
        let result = (|| {
            if cache.as_ref().is_none_or(|doc| doc.revision != revision) {
                cache = Some(SelectionDocument {
                    revision,
                    document: TextDocument::from_source(&source)?,
                    annotation_check: None,
                });
            }
            let cache = cache.as_mut().unwrap();
            let mut layout = cache.document.page(page)?;
            let annotation_check = cache.annotation_check.get_or_insert_with(|| {
                source
                    .read_bytes()
                    .and_then(|bytes| crate::pdfseal::editable_document(&bytes).map(|_| ()))
            });
            if matches!(purpose, TextPurpose::Markup) {
                annotation_check.as_ref().map_err(Clone::clone)?;
            }
            layout.allows_annotations = annotation_check.is_ok();
            Ok(layout)
        })();
        report(
            hwnd,
            &events,
            Event::Layout {
                revision,
                page,
                purpose,
                result,
            },
        );
    }
}

pub fn report(hwnd: usize, events: &Sender<Event>, event: Event) {
    if events.send(event).is_ok() {
        unsafe { PostMessageW(hwnd as _, READY, 0, 0) };
    }
}

pub(super) fn spawn(
    hwnd: usize,
    events: Sender<Event>,
    launch_path: Option<PathBuf>,
) -> Result<Sender<Job>, String> {
    let (tx, rx) = channel();
    std::thread::Builder::new()
        .name("pdf-render".into())
        .spawn(move || run(hwnd, rx, events, launch_path, Document::open_file))
        .map_err(|e| e.to_string())?;
    Ok(tx)
}

fn run(
    hwnd: usize,
    jobs: Receiver<Job>,
    events: Sender<Event>,
    launch_path: Option<PathBuf>,
    mut open_file: impl FnMut(&Path) -> Result<Document, String>,
) {
    // Open on the render thread while the UI is being built. Activation still
    // owns the revision and receives exactly one Opened event, including on error.
    let mut launch = launch_path.map(|path| {
        let result = open_file(&path);
        (path, result)
    });
    let mut active: Option<(u64, Document)> = None;
    while let Ok(first) = jobs.recv() {
        // A newer activation supersedes queued tab switches. The UI sends a
        // render only after the current revision has successfully opened.
        let mut job = first;
        for newer in jobs.try_iter() {
            launch = None;
            job = newer;
        }
        let prepared = launch.take().and_then(|(path, result)| match &job {
            Job::Open { path: target, .. } if *target == path => Some(result),
            _ => None,
        });
        match job {
            Job::Close => active = None,
            Job::Open { revision, .. } | Job::Restore { revision, .. } => {
                active = None;
                let opened = (|| {
                    let (doc, source) = match job {
                        Job::Open { path, .. } => {
                            let doc = prepared.unwrap_or_else(|| open_file(&path))?;
                            let source = Ok(doc.signing_source());
                            (doc, source)
                        }
                        Job::Restore { source, .. } => {
                            (Document::from_source(&source)?, Ok(source))
                        }
                        _ => unreachable!(),
                    };
                    let opened = OpenedDocument {
                        pages: doc.page_count(),
                        source,
                    };
                    active = Some((revision, doc));
                    Ok(opened)
                })();
                report(hwnd, &events, Event::Opened(revision, opened));
            }
            Job::Render {
                revision,
                ticket,
                page,
                area,
                zoom,
                cache_pixels,
            } => {
                let Some((current, doc)) = &active else {
                    continue;
                };
                if *current != revision {
                    continue;
                }
                let result = doc.render_page(page, area, zoom, cache_pixels);
                report(
                    hwnd,
                    &events,
                    Event::Painted(ticket, cache_pixels.is_some(), result),
                );
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn launch_opens_before_activation_and_retries_only_on_a_new_request() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("launch.pdf");
        let launch = path.clone();
        let (jobs, requests) = channel();
        let (events, replies) = channel();
        let (observed, attempts) = channel();
        let timeout = Duration::from_secs(5);
        let renderer = std::thread::spawn(move || {
            run(0, requests, events, Some(launch), |path| {
                let result = Document::open_file(path);
                observed.send(path.to_owned()).unwrap();
                result
            });
        });

        // The launch open finishes before the UI has even sent a tab activation.
        assert_eq!(attempts.recv_timeout(timeout).unwrap(), path);
        assert!(replies.try_recv().is_err());
        std::fs::write(&path, crate::highlight_roundtrip::fixture()).unwrap();
        jobs.send(Job::Open {
            revision: 1,
            path: path.clone(),
        })
        .unwrap();
        assert!(matches!(
            replies.recv_timeout(timeout),
            Ok(Event::Opened(1, Err(_)))
        ));
        assert!(attempts.try_recv().is_err());

        jobs.send(Job::Open {
            revision: 2,
            path: path.clone(),
        })
        .unwrap();
        assert_eq!(attempts.recv_timeout(timeout).unwrap(), path);
        assert!(
            matches!(replies.recv_timeout(timeout), Ok(Event::Opened(2, Ok(doc))) if doc.pages == 1)
        );
        drop(jobs);
        renderer.join().unwrap();
    }

    #[test]
    fn a_different_activation_or_queued_close_discards_the_early_open() {
        let launch = PathBuf::from("launch.pdf");
        for (target, close_first) in [(PathBuf::from("other.pdf"), false), (launch.clone(), true)] {
            let (jobs, requests) = channel();
            let (events, replies) = channel();
            if close_first {
                jobs.send(Job::Close).unwrap();
            }
            jobs.send(Job::Open {
                revision: 2,
                path: target.clone(),
            })
            .unwrap();
            drop(jobs);

            let mut attempts = Vec::new();
            run(0, requests, events, Some(launch.clone()), |path| {
                attempts.push(path.to_owned());
                Err("missing file".into())
            });
            assert_eq!(attempts, [launch.clone(), target]);
            assert!(matches!(replies.try_recv(), Ok(Event::Opened(2, Err(_)))));
            assert!(replies.try_recv().is_err());
        }
    }
}
