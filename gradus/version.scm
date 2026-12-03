;;; gradus/version.scm — the version, read from the one file that holds it.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;; Two constants lived in two modules and had already drifted apart: the
;; console reported 0.3.0 while the provenance written onto every installed
;; machine said 0.1.0.  A provenance that disagrees with the installer it came
;; from is worse than no provenance, so both read from here.
;;
;; Here in turn reads VERSION, because that is what AGENTS.md names as the
;; product version and what a packager looks for.
;;
;; The file is found through `%load-path', not through `current-filename': an
;; installed gradus loads this module from bytecode, where `current-filename'
;; is #f — so the packaged installer answered 0.0.0-unknown while the checkout
;; answered correctly.  Every directory gradus is loaded from is on the load
;; path, and the tree root is one of them: `.` from a checkout, `share/gradus'
;; when installed.

(define-module (gradus version)
  #:use-module (ice-9 textual-ports)
  #:use-module (ice-9 string-fun)
  #:use-module (srfi srfi-1)
  #:export (%version
            %contract-version
            %version-file
            %version-directory))

;; The first load-path directory that carries a VERSION file.  The walk is
;; bounded by the path itself, so a tree without one simply reports nothing.
(define %version-directory
  (find (lambda (directory)
          (file-exists? (string-append directory "/VERSION")))
        %load-path))

(define %version-file
  (and %version-directory (string-append %version-directory "/VERSION")))

(define %version
  (if %version-file
      (call-with-input-file %version-file
        (lambda (port) (string-trim-both (get-string-all port))))
      ;; A tree without VERSION is not a release.  Saying so beats refusing to
      ;; start.
      "0.0.0-unknown"))

;; The contract version: 1 while every caller written against it still works.
(define %contract-version 1)
