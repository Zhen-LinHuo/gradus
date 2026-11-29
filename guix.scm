;;; guix.scm — the locked environment for the documentation build.
;;;
;;; Everything the site needs, and nothing else: mkdocs, the Material theme
;;; and mike, all from Guix.  The install step is `guix shell -f guix.scm`,
;;; which is what `make site` and the CI workflow both invoke — the version
;;; that runs is the one this file pins, not whatever PyPI serves today.
;;;
;;;   guix shell -f guix.scm -- make site        build both languages
;;;   guix shell -f guix.scm -- make site-deploy publish with mike
(use-modules (gnu packages))

(specifications->manifest
 '("python-mkdocs"
   "python-mkdocs-material"
   "python-pymdown-extensions"
   "python-mike"))
