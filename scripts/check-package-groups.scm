;;; check-package-groups.scm — every package a group names must exist.
;;;
;;; A group lists packages by string.  A name the Guix we run against does not
;;; know fails only when someone selects that group in the wizard — the worst
;;; moment to find out, and invisible to `make check` unless something resolves
;;; the names.  This resolves them all in one process and names the group that
;;; broke.
;;;
;;; Usage:
;;;   guix shell -q guix guile -- guile -L . scripts/check-package-groups.scm
;;;
;;; Exits non-zero when a group fails, so a build can depend on it.

(use-modules (gradus package-groups)
             (gnu packages)              ;specification->package
             (guix packages)
             (ice-9 format)
             (srfi srfi-1))

(define (unresolved group spec)
  (catch #t
    (lambda () (specification->package spec) #f)
    (lambda (key . args) spec)))

(let ((failures
       (append-map (lambda (id)
                     (let ((bad (filter-map (lambda (spec)
                                              (and (unresolved id spec)
                                                   (cons id spec)))
                                            (package-group-packages id))))
                       bad))
                   (package-group-ids))))
  (if (null? failures)
      (begin
        (format #t "ok: every package in ~a groups resolves~%"
                (length (package-group-ids)))
        0)
      (begin
        (for-each (lambda (f)
                    (format (current-error-port) "FAIL: group ~a names ~s, which does not exist~%"
                            (car f) (cdr f)))
                  failures)
        1)))
