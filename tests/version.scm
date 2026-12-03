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
             (ice-9 regex)
             (gradus version))

(define runner (test-runner-simple))
(test-with-runner runner

  (test-begin "version")

  (test-assert "VERSION is found beside the tree root"
    (and %version-file (file-exists? %version-file)))

  ;; The packaged installer loads this module from bytecode, where
  ;; `current-filename' is #f: an installed gradus answered 0.0.0-unknown while
  ;; the checkout answered correctly.  The file is found through the load path
  ;; now, and this says so — the load path is the one thing both layouts share.
  (test-assert "the version file is found through the load path"
    (and %version-directory (member %version-directory %load-path)))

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

  ;; The documents restate the product version, so they are where it drifts
  ;; to: they said 0.3.0 while VERSION said 0.5.0.  The check reads the first
  ;; lines of each document and looks for the number VERSION holds.
  ;;
  ;; A substring, not a regex on the surrounding words: the Chinese pages carry
  ;; the version behind their own label, and a source file that names it in
  ;; Chinese does not survive a build with no UTF-8 locale.
  (define (head text lines)
    (let loop ((rest (string-split text #\newline)) (left lines) (acc '()))
      (if (or (zero? left) (null? rest))
          (string-join (reverse acc) "\n")
          (loop (cdr rest) (- left 1) (cons (car rest) acc)))))

  (for-each
   (lambda (file)
     (test-assert (string-append file " states the product version")
       (and (file-exists? file)
            (string-contains (head (call-with-input-file file get-string-all) 12)
                             %version))))
   '("docs/architecture.md" "docs/contract.md" "docs/implementation.md"
     "docs/architecture.zh.md" "docs/contract.zh.md" "docs/implementation.zh.md"))

  (test-end "version"))
