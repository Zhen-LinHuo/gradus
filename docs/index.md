# Documentation

Gradus is a generic installer for GNU Guix System: it turns installation
decisions into an installed system and into the declaration that describes it.
The documents below are the specification — code is written from them, and the
acceptance tests in `testing.md` are derived from them.

| Document | Answers | Read it when |
|:--|:--|:--|
| [Contract](contract.md) | What the installer accepts, produces and promises | You are writing an answer file, driving the CLI, or consuming the artefacts |
| [Pages](pages.md) | What each wizard page collects, defaults to and refuses | You are building or reviewing a front end |
| [Install flow](install-flow.md) | The stage order, and why each setting exists | You are deciding where a new setting belongs |
| [Architecture](architecture.md) | Layers, the core's data contracts, the filesystem capability table | You are changing the code |
| [Web UI](webui.md) | The browser front end: stack, theming, API | You are working on the web front end |
| [Testing](testing.md) | Acceptance tests and the hardware matrix | You are preparing a release |
| [Implementation](implementation.md) | Language, module layout, Guix boundary, coding conventions | You are adding a module |
| [Upstream](upstream.md) | What belongs in Guix and what belongs here | You are deciding where a feature goes |

The roadmap — what is implemented and what is next — lives in `README.md`.
