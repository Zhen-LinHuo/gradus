;;; tests/version.scm — the product version has one source.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;; VERSION and the Scheme constant drifted apart once — the console said 0.3.0
;; while every installed machine's provenance said 0.1.0 — so the constant now
;; reads the file.  These tests hold that arrangement in place: the value comes
;; from VERSION, and VERSION says what the release tag says.

(use-modules (srfi srfi-64)
             (srfi srfi-1)
             (ice-9 textual-ports)
             (ice-9 string-fun)
             (gradus version))

(define runner (test-runner-simple))
(test-with-runner runner

  (test-begin "version")

  (test-assert "VERSION is found beside the tree root"
    (and %version-file (file-exists? %version-file)))

  (test-equal "the value is VERSION's, trimmed"
    (call-with-input-file %version-file
      (lambda (port) (string-trim-both (get-string-all port))))
    %version)

  (test-assert "it is a version, not a placeholder"
    (not (string-prefix? "0.0.0-unknown" %version)))

  (test-assert "three numeric components"
    (let ((parts (string-split %version #\.)))
      (and (= 3 (length parts))
           (every (lambda (p)
                    (and (not (string-null? p))
                         (every char-numeric? (string->list p))))
                  parts))))

  (test-equal "the contract version is 1"
    1
    %contract-version)

  (test-end "version"))
