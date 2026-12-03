;;; gradus/version.scm — the version, read from the one file that holds it.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;; Two constants lived in two modules and had already drifted apart: the
;; console reported 0.3.0 while the provenance written onto every installed
;; machine said 0.1.0.  A provenance that disagrees with the installer it came
;; from is worse than no provenance, so both read from here.
;;
;; Here in turn reads VERSION at the root of the tree, because that is what
;; AGENTS.md names as the product version and what a packager looks for.  The
;; path is resolved from this file's own location rather than from the working
;; directory, so the value does not depend on where the installer was started.

(define-module (gradus version)
  #:use-module (ice-9 textual-ports)
  #:use-module (ice-9 string-fun)
  #:export (%version
            %contract-version
            %version-file))

;; Walk up from this file until VERSION turns up.  In the tree that is one
;; level up; the walk stops at the root so an installed copy that has no
;; VERSION beside it does not search the whole file system.
(define %version-file
  (and (current-filename)
       (let loop ((dir (dirname (current-filename))))
         (let ((candidate (string-append dir "/VERSION")))
           (cond ((file-exists? candidate) candidate)
                 ((string=? dir "/") #f)
                 (else (loop (dirname dir))))))))

(define %version
  (if %version-file
      (call-with-input-file %version-file
        (lambda (port) (string-trim-both (get-string-all port))))
      ;; A tree without VERSION is not a release.  Saying so beats refusing to
      ;; start, and the substituted package has no VERSION beside it.
      "0.0.0-unknown"))

;; The contract version: 1 while every caller written against it still works.
(define %contract-version 1)
