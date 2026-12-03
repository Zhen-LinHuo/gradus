;;; gradus/wizard.scm — the interactive page flow, independent of any
;;; front-end.  A TUI, a Web UI or a test driver all drive the same machine.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus wizard)
  #:use-module (ice-9 match)
  #:use-module (ice-9 optargs)
  #:use-module (gradus fs)
  #:use-module (srfi srfi-1)
  #:export (%wizard-steps
            %visible-steps
            firmware-bootloader
            with-defaults
            storage-answers
            default-swap-size
            make-wizard
            wizard-answers
            wizard-step
            wizard-language
            wizard-set-language
            wizard-next
            wizard-back
            wizard-set
            wizard-complete?))

;; The order a human meets the questions in.  `install' is not a question: it
;; is the gate the operator walks through when every page is answered.
;; The order follows YaST's flow, not Agama's: keyboard and disk come early,
;; the source is chosen before the software that will be fetched from it, and
;; the system-wide settings (timezone, NTP) sit near the end.
(define %wizard-steps
  '(language locale storage source desktop software boot network users
    review install))

;; What a front end may show in its sidebar (docs/pages.md, "Steps and
;; pages").  This is a *presentation* of the page list, not a second list of
;; pages: `settings` stands for `locale … users` collapsed into one step, and
;; the console — which walks the pages linearly — ignores it entirely.
(define %visible-steps
  '((language . "Language")
    (settings . "Installation Settings")
    (install . "Install")))

;; A wizard holds three things: the answers collected so far, the current step,
;; and the interface language.  The language is deliberately *not* an answer:
;; the answer file has a closed set of keys and the interface language is not
;; one of them.  Every transition returns a new wizard, which is what makes the
;; flow testable without a terminal.

(define %default-language 1)          ; 0 Chinese, 1 English

;; Keys the pages do not ask about.  They are part of the answer shape, so the
;; wizard owns them rather than any one front-end.
(define (firmware-bootloader)
  "The bootloader this machine can actually boot: EFI where the firmware
provides it, BIOS otherwise."
  (if (file-exists? "/sys/firmware/efi") 'grub-efi 'grub-bios))

(define (%answer-defaults)
  ;; Version 2: the pages below collect an NTP policy, a root SSH policy and
  ;; their keys, which version 1 had no field for.
  `((schema-version . 2)
    (profile . "headless")
    (host-name . "gradus")
    ;; A machine must be installable without visiting a boot page; the page
    ;; itself arrives later and overrides this.
    (boot . ((bootloader . ,(firmware-bootloader)) (timeout . 5)))))

(define (with-defaults answers)
  "Fill in the keys the wizard does not ask about, without overriding anything
the operator chose."
  (append answers
          (filter (lambda (pair) (not (assq (car pair) answers)))
                  (%answer-defaults))))

(define (default-swap-size ram-mib)
  "The swap size to propose for a machine with RAM-MIB of memory: as much as
the memory itself, never below 1 GiB, never above 8 GiB.  The operator can
always type another number, including 0."
  (min 8192 (max 1024 ram-mib)))

(define* (storage-answers mode disk #:key (esp-size 1024) (swap-size 0)
                          (root-size 0) filesystem encryption
                          table-type options mounts)
  "The storage answer for MODE and DISK.  It is an alist, and it is built here
so that a front-end cannot get the shape wrong."
  (append (list (cons 'mode mode) (cons 'disk disk)
                (cons 'esp-size esp-size)
                (cons 'swap-size swap-size)
                (cons 'root-size root-size)
                (cons 'filesystem (or filesystem (fs-default))))
          ;; The three schema 2 additions: the table the firmware has to read,
          ;; the options the root file system is mounted with, and the disks
          ;; beyond this one.  Each is omitted when the front end did not ask,
          ;; so the defaults stay the validator's.
          (if table-type (list (cons 'table-type table-type)) '())
          (if (and options (> (string-length options) 0))
              (list (cons 'options options))
              '())
          (if (and mounts (pair? mounts))
              (list (cons 'mounts mounts))
              '())
          (if encryption (list (cons 'encryption encryption)) '())
          (if (eq? mode 'lvm)
              '((volume-group . "vg0")
                (volumes ((name . "root") (size . "100%FREE"))))
              '())))

(define (make-wizard)
  "A wizard at the first step, with no answers."
  (list '() (car %wizard-steps) %default-language))

(define (wizard-answers wizard)
  "The answers collected so far, as an alist."
  (car wizard))

(define (wizard-step wizard)
  "The current step, one of `%wizard-steps'."
  (cadr wizard))

(define (wizard-language wizard)
  "The interface language index: 0 Chinese, 1 English."
  (caddr wizard))

(define (wizard-set-language wizard language)
  "Record LANGUAGE as the interface language."
  (list (wizard-answers wizard) (wizard-step wizard) language))

(define (wizard-next wizard)
  "Move to the following step; staying put at the last one is not an error."
  (let ((rest (memq (wizard-step wizard) %wizard-steps)))
    (if (and (pair? rest) (pair? (cdr rest)))
        (list (wizard-answers wizard) (cadr rest) (wizard-language wizard))
        wizard)))

(define (wizard-back wizard)
  "Move to the previous step; staying put at the first one is not an error."
  (let loop ((remaining %wizard-steps)
             (previous #f))
    (match remaining
      ((step . rest)
       (if (eq? step (wizard-step wizard))
           (if previous
               (list (wizard-answers wizard) previous (wizard-language wizard))
               wizard)
           (loop rest step)))
      (() wizard))))

(define (alist-remove alist key)
  "ALIST without KEY.  Pure: the wizard never mutates a value it was given."
  (filter (lambda (pair) (not (eq? (car pair) key))) alist))

(define (wizard-set wizard key value)
  "Record KEY as VALUE in the answers, replacing any earlier value."
  (list (acons key value (alist-remove (wizard-answers wizard) key))
        (wizard-step wizard)
        (wizard-language wizard)))

(define (wizard-complete? wizard)
  "Whether every step has been visited and the wizard sits at `install'."
  (eq? (wizard-step wizard) 'install))
