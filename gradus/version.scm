;;; gradus/version.scm — the version, in one place.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;; Two constants lived in two modules and had already drifted apart: the
;; console reported 0.3.0 while the provenance written onto every installed
;; machine said 0.1.0.  A provenance that disagrees with the installer it came
;; from is worse than no provenance, so both read them from here.

(define-module (gradus version)
  #:export (%version
            %contract-version))

;; The product version.  The contract version below is what a caller can rely
;; on; see docs/contract.md for what changes each of them.
(define %version "0.5.0")

;; The contract version: 1 while every caller written against it still works.
(define %contract-version 1)
