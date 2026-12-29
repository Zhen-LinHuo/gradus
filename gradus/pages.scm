;;; gradus/pages.scm — the page model every front end shares.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

;;; A front end renders pages; it does not decide what a page collects.
;;; This module owns the two things a front end must not invent: the option
;;; lists (the core returns the whole list, the front end decides how much of
;;; it is on screen at once) and the fields themselves, which are plain data.
;;; The answer-writing stays in (gradus wizard); what lives here is the shape
;;; of a question, never the shape of an answer.
;;;
;;; Values travel positionally, in the order `page-fields' produced them —
;;; the same order the console front end already reads them in — so no
;;; wire format has to agree on a slug derived from a label.

(define-module (gradus pages)
  #:use-module (gradus wizard)
  #:use-module (gradus fs)
  #:use-module (gradus summary)
  #:use-module (ice-9 format)
  #:use-module (ice-9 rdelim)
  #:use-module (ice-9 popen)
  #:use-module (srfi srfi-35)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (;; hardware probes
            disk-name disk-size disk-size-label whole-disks mounted-pairs
            disk-mounts ram-mib
            ;; network probes
            interface-kind interface-carrier physical-interfaces
            interface-addresses interface-lease interface-report resolvers
            read-file-or-default-gateway
            ;; option lists
            %keyboards %timezones %locales %ntp-policies %interface-languages
            %bootloaders %kernels %address-modes %root-ssh-policies
            boot-timeout-field boot-timeout-value
            ;; the field model
            make-field field-label field-kind field-value field-options
            gnu-directory-hint
            make-table field-columns field-actions field-detail
            make-section make-summary
            summary-rows summary-page summary-read-only?
            field-with-value
            salt
            ;; the page model
            page-title page-intro page-fields page-apply page-actions?))

;;; Hardware probes.  They read /sys and /proc, so no front end has to become
;;; the only place that knows how many disks this machine has.

(define (disk-name entry)
  "The device node for the whole disk ENTRY."
  (string-append "/dev/" entry))

(define (disk-size entry)
  "Size of the block device ENTRY in GB, from sysfs."
  (let ((path (format #f "/sys/block/~a/size" entry)))
    (if (file-exists? path)
        (let ((sectors (call-with-input-file path
                         (lambda (port)
                           (or (string->number (string-trim-both (read-line port))) 0)))))
          (/ (* sectors 512.0) (expt 1024 3)))
        0)))

(define (whole-disks)
  "Whole block devices.  Loop, ram and device-mapper nodes are not disks.  A
disk that is in use is listed too: hiding a disk the operator expects is
worse than showing it with a warning."
  (let ((dir (opendir "/sys/block")))
    (let loop ((found '()))
      (let ((entry (readdir dir)))
        (cond ((eof-object? entry)
               (closedir dir)
               (reverse found))
              ((or (member entry '("." ".."))
                   (string-prefix? "loop" entry)
                   (string-prefix? "ram" entry)
                   (string-prefix? "zram" entry)
                   (string-prefix? "sr" entry)
                   ;; A floppy is removable media like the optical drive above:
                   ;; it reports a size near zero, sits first in /sys/block,
                   ;; and would be picked as the target — where disk-busy?
                   ;; rightly refuses it.
                   (string-prefix? "fd" entry)
                   (string-prefix? "dm-" entry)
                   (string-prefix? "md" entry))
               (loop found))
              ((not (file-exists? (format #f "/sys/block/~a/size" entry)))
               (loop found))
              (else (loop (cons entry found))))))))

;;; Network probing.  Like the disk probes above: the core reads the system so
;;; no front end can disagree about what this machine has (architecture.md).
;;; docs/pages.md page 7 says what the page must know: the interfaces, their
;;; kind, whether a cable is in, and what addressing they already have.

(define (read-file-or path fallback)
  (if (file-exists? path)
      (call-with-input-file path
        (lambda (port) (string-trim-both (read-string port))))
      fallback))

(define (interface-kind name)
  "What kind of interface NAME is, from the kernel's own view: a wireless
device is one with a `wireless' directory in sysfs, a bond or bridge names
itself in sysfs."
  (let ((base (format #f "/sys/class/net/~a" name)))
    (cond ((file-exists? (format #f "~a/wireless" base)) 'wireless)
          ((file-exists? (format #f "~a/bonding" base)) 'bond)
          ((file-exists? (format #f "~a/bridge" base)) 'bridge)
          (else 'ethernet))))

(define (interface-carrier name)
  "Whether NAME has a carrier: a cable in, or an association.  #f when the
kernel does not say, which is the case for interfaces that are down."
  (equal? (read-file-or (format #f "/sys/class/net/~a/carrier" name) "") "1"))

(define (physical-interfaces)
  "The interfaces an operator could install through: loopback and the
devices this live environment created for itself (veth, tap, dummy) are not
installation targets."
  (let ((dir (opendir "/sys/class/net")))
    (let loop ((found '()))
      (let ((entry (readdir dir)))
        (cond ((eof-object? entry)
               (closedir dir)
               (sort (reverse found) string<?))
              ((member entry '("." ".." "lo"))
               (loop found))
              ((or (string-prefix? "veth" entry)
                   (string-prefix? "tap" entry)
                   (string-prefix? "dummy" entry))
               (loop found))
              (else (loop (cons entry found))))))))

(define (interface-addresses name)
  "The IPv4 addresses NAME currently has, in CIDR form.  Read from `ip -4
addr show', because that is the one place the prefix length and the address
are together."
  (let* ((port (open-input-pipe
                (format #f "ip -4 -o addr show dev ~a 2>/dev/null" name)))
         (text (read-string port)))
    (close-pipe port)
    (filter-map (lambda (line)
                  (let ((at (string-contains line " inet ")))
                    (and at
                         (let ((rest (substring line (+ at 6))))
                           (car (string-tokenize rest))))))
                (string-split text #\newline))))

(define (interface-lease name)
  "The address, gateway and DNS a lease gave NAME, when the live environment
got one.  Empty when the interface has no address yet."
  (let ((addresses (interface-addresses name)))
    (and (pair? addresses)
         (list (cons 'address (car addresses))
               (cons 'gateway (read-file-or-default-gateway))
               (cons 'dns (resolvers))))))

(define (read-file-or-default-gateway)
  "The default gateway from /proc/net/route: the route with destination
00000000, whose gateway is little-endian hex."
  (let ((lines (string-split
                (read-file-or "/proc/net/route" "") #\newline)))
    (let loop ((lines (if (pair? lines) (cdr lines) '())))
      (if (null? lines)
          ""
          (let ((fields (string-tokenize (car lines))))
            (if (and (>= (length fields) 3)
                     (string=? (list-ref fields 1) "00000000"))
                (let ((hex (list-ref fields 2)))
                  (format #f "~a.~a.~a.~a"
                          (string->number (substring hex 6 8) 16)
                          (string->number (substring hex 4 6) 16)
                          (string->number (substring hex 2 4) 16)
                          (string->number (substring hex 0 2) 16)))
                (loop (cdr lines))))))))

(define (resolvers)
  "The name servers the live environment is using."
  (let ((lines (string-split (read-file-or "/etc/resolv.conf" "") #\newline)))
    (filter-map (lambda (line)
                  (let ((fields (string-tokenize line)))
                    (and (pair? fields) (string=? (car fields) "nameserver")
                         (cadr fields))))
                lines)))

(define (interface-report)
  "One row per interface the page shows: (name kind carrier lease?).  This is
the detection docs/pages.md asks for before the page is drawn."
  (map (lambda (name)
         (list name
               (symbol->string (interface-kind name))
               (if (interface-carrier name) "yes" "no")
               (if (interface-lease name) "yes" "no")))
       (physical-interfaces)))

(define (mounted-pairs)
  "The (device . mount-point) pairs currently mounted."
  (let ((lines (string-split
                (call-with-input-file "/proc/mounts" read-string) #\newline)))
    (filter-map
     (lambda (line)
       (let ((fields (string-split line #\space)))
         (and (>= (length fields) 2)
              (cons (list-ref fields 0) (list-ref fields 1)))))
     lines)))

(define (disk-mounts disk)
  "Mount points held by DISK or any of its partitions."
  (filter-map (lambda (entry)
                (and (string-prefix? disk (car entry)) (cdr entry)))
              (mounted-pairs)))

(define (ram-mib)
  "The machine's memory, in MiB, from /proc/meminfo."
  (call-with-input-file "/proc/meminfo"
    (lambda (port)
      (let loop ((line (read-line port)))
        (cond ((eof-object? line) 1024)
              ((string-prefix? "MemTotal:" line)
               (let ((fields (string-tokenize line)))
                 (max 1024 (quotient (or (string->number (cadr fields)) 1048576) 1024))))
              (else (loop (read-line port))))))))

;;; Option lists.  The whole list, always: trimming it is a front end's
;;; decision, never this module's.

(define %keyboards
  '("us" "gb" "de" "fr" "es" "it" "pt" "nl" "be" "ch" "at" "se" "no" "dk"
    "fi" "is" "pl" "cz" "sk" "hu" "ro" "ru" "ua" "tr" "gr" "il" "br" "ca"
    "dvorak" "colemak"))

(define %timezones
  '("UTC" "Europe/London" "Europe/Dublin" "Europe/Lisbon" "Europe/Madrid"
    "Europe/Paris" "Europe/Brussels" "Europe/Amsterdam" "Europe/Berlin"
    "Europe/Zurich" "Europe/Vienna" "Europe/Prague" "Europe/Warsaw"
    "Europe/Budapest" "Europe/Rome" "Europe/Athens" "Europe/Helsinki"
    "Europe/Stockholm" "Europe/Oslo" "Europe/Copenhagen" "Europe/Kyiv"
    "Europe/Moscow" "Europe/Istanbul" "Asia/Jerusalem" "Asia/Dubai"
    "Asia/Karachi" "Asia/Kolkata" "Asia/Dhaka" "Asia/Bangkok"
    "Asia/Shanghai" "Asia/Hong_Kong" "Asia/Taipei" "Asia/Singapore"
    "Asia/Tokyo" "Asia/Seoul" "Australia/Sydney" "Australia/Perth"
    "Pacific/Auckland" "America/Sao_Paulo" "America/Argentina/Buenos_Aires"
    "America/Santiago" "America/Mexico_City" "America/Los_Angeles"
    "America/Denver" "America/Chicago" "America/New_York" "America/Toronto"
    "Africa/Cairo" "Africa/Lagos" "Africa/Johannesburg" "Africa/Nairobi"))

(define %locales
  '("en_US.utf8" "en_GB.utf8" "de_DE.utf8" "fr_FR.utf8" "es_ES.utf8"
    "it_IT.utf8" "pt_PT.utf8" "pt_BR.utf8" "nl_NL.utf8" "sv_SE.utf8"
    "da_DK.utf8" "fi_FI.utf8" "nb_NO.utf8" "pl_PL.utf8" "cs_CZ.utf8"
    "ru_RU.utf8" "uk_UA.utf8" "tr_TR.utf8" "el_GR.utf8" "he_IL.utf8"
    "ar_SA.utf8" "hi_IN.utf8" "zh_CN.utf8" "zh_TW.utf8" "ja_JP.utf8"
    "ko_KR.utf8"))

;; The three time policies the contract offers, with the label a page shows.
;; `off' and `once' install no service at all, which is why they are named
;; rather than implied by a checkbox: the difference is visible in the
;; installed system.
(define %ntp-policies
  '((off . "Off") (once . "Synchronize once") (daemon . "Run as daemon")))

(define %interface-languages '(("English" . 1) ("中文" . 0)))

(define %bootloaders '("grub-efi" "grub-bios" "none"))

(define %kernels '("linux-libre"))

(define %address-modes '("Automatic (DHCP)" "Static"))

(define %root-ssh-policies
  '(("disabled" . disabled) ("key only" . key-only) ("password" . password)))

;;; The field model.  A field is data: a label, a kind, a value and the
;;; options a menu offers.  `kind' is one of menu, text, password, check or
;;; action; a list of things is a text field with one entry per line, which
;;; is what the multi-line conventions below say in their own labels.

(define (gnu-directory-hint present? checked?)
  "What the gnu-directory checkbox says about the partition it sits on.

Four states, because two independent facts meet here: what the operator
decides, and what the partition already holds.  The checkbox is never
pre-selected -- a directory that happens to be there is information, not
consent -- so the unchecked state on a partition with no gnu/ directory says
nothing at all: nothing will happen, and a hint that says so would be noise
on the one line the page has for it.

PRESENT? is whether gnu/ is already there.  On a partition the installer
formats it cannot be -- the partition is about to be written empty -- so the
two states that mention reuse belong to an adopted volume, where the
directory can genuinely be waiting."
  (cond ((and checked? present?)
         "will reuse the existing /gnu directory under this partition")
        (checked?
         "will create the /gnu directory and its subdirectories under this partition")
        (present?
         "a /gnu directory was found under this partition")
        (else "")))

(define (make-field label kind value options)
  (vector label kind value options))

;; A table is a field whose value is a list of rows rather than a string, and
;; which additionally carries its columns and the row actions the page allows.
;; docs/pages.md defines it; the extra slots are appended so that every
;; existing four-slot field keeps working unchanged.
;;
;;   (make-table label columns actions rows [detail])
;;
;; COLUMNS is a list of (name . kind) where kind is text, menu or check; a
;; menu column carries its options as (name kind options).  DETAIL is the same
;; shape for the columns the row's own detail page collects — docs/pages.md,
;; "Tables": a table shows what identifies a row, and the row's `edit` action
;; opens a page with everything else.  ROWS is a list of rows: the summary
;; cells first, then the detail cells, so one row is always the whole record.
(define* (make-table label columns actions rows #:optional (detail '()))
  (vector label 'table rows '() columns actions detail))

;; A section is a heading on a run of controls (docs/pages.md, "Sections").
;; It carries no setting: its value is its heading, and `page-apply` skips it
;; the way it skips any control without a value, so the positions of the real
;; values do not move.
(define (make-section heading)
  (make-field heading 'section #f '()))

;; A summary is a block on the settings screen standing for one page
;; (docs/pages.md, "The summary block").  It carries no value at all: its rows
;; are a rendering of answers other pages own, and posting them back would be
;; a second writer for the same setting.
;;
;;   (make-summary heading page rows [read-only?])
;;
;; ROWS is a list of (key . rendered-value) pairs, in the order the page
;; decides.  PAGE is the step a front end jumps to for "change…"; an empty
;; string, or READ-ONLY? true, means the block is shown but not openable.
;;
;; The slots are chosen so the generic accessors keep working: the label is
;; the heading, the kind is `summary`, and the *value* is the rows — a summary
;; has no value of its own because its rows are the values other pages own.
(define* (make-summary heading page rows #:optional (read-only? #f))
  (vector heading 'summary rows page read-only?))

(define (summary-rows s) (vector-ref s 2))
(define (summary-page s) (vector-ref s 3))
(define (summary-read-only? s) (vector-ref s 4))

(define (field-label f) (vector-ref f 0))
(define (field-kind f) (vector-ref f 1))
(define (field-value f) (vector-ref f 2))
(define (field-options f) (vector-ref f 3))

(define (field-columns f)
  "The summary columns of a table field, or #f for any other kind."
  (and (> (vector-length f) 4) (vector-ref f 4)))

(define (field-actions f)
  "The row actions a table field allows, or #f for any other kind."
  (and (> (vector-length f) 5) (vector-ref f 5)))

(define (field-detail f)
  "The columns a table row's detail page collects, or '() when the row
collects everything in its summary columns."
  (and (> (vector-length f) 6) (vector-ref f 6)))

(define (field-with-value f v)
  (case (field-kind f)
    ((table)
     (vector (field-label f) 'table v '()
             (field-columns f) (field-actions f) (field-detail f)))
    ((summary)
     ;; A summary's rows are not a value a front end may replace: keep every
     ;; slot, or summary-page/summary-read-only? read past the end.
     (vector (field-label f) 'summary (summary-rows f)
             (summary-page f) (summary-read-only? f)))
    (else
     (make-field (field-label f) (field-kind f) v (field-options f)))))

(define (salt)
  "A crypt(3) salt, so the password never leaves this process in clear."
  (let ((chars "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"))
    (string-append "$6$"
                   (list->string
                    (map (lambda (ignored)
                           (string-ref chars (random (string-length chars))))
                         (iota 8)))
                   "$")))

;;; The page model.

(define (page-title step)
  "What a front end shows as the heading of STEP."
  (case step
    ((language) "Interface language")
    ((locale) "Localisation")
    ((storage) "Storage")
    ((source) "Source")
    ((desktop) "Desktop")
    ((software) "Software")
    ((boot) "Boot")
    ((network) "Network")
    ((users) "Users")
    ((review) "Installation Settings")
    ((install) "Install")
    (else (symbol->string step))))

(define (page-intro step)
  "One sentence saying why this page exists, empty where the heading is enough."
  (case step
    ((storage)
     "Which disk is written, what is created on it, and what is left alone.")
    ((source)
     "Where packages come from, and what may be fetched through a proxy.")
    ((review)
     "Every setting, in one place. Open a block to change it, or install.")
    (else "")))

(define (page-actions? step)
  "Whether STEP collects no fields but an action: the last two pages."
  (memq step '(review install)))

(define (disk-size-label size)
  "SIZE in GiB as the label wants it: one decimal, never scientific
notation — a floppy reports 3.8e-6 GiB and the raw float prints exactly
that."
  (format #f "~a" (exact->inexact (/ (round (* size 10)) 10))))

(define (disk-labels)
  (map (lambda (entry)
         (format #f "~a  (~a GiB)" (disk-name entry)
                 (disk-size-label (disk-size entry))))
       (whole-disks)))

(define (page-fields step wizard)
  "The fields of STEP as plain data.  Empty for the pages that offer only an
action.  Every field list follows docs/pages.md: a front end may render it
differently, never collect differently."
  (case step
    ((language)
     (list (make-field "Interface language" 'menu
                       (if (= (wizard-language wizard) 0) "中文" "English")
                       (map car %interface-languages))))
    ((locale)
     (list (make-field "Keyboard layout" 'menu "us" %keyboards)
           (make-field "Timezone" 'menu "UTC" %timezones)
           (make-field "Locale" 'menu "en_US.utf8" %locales)
           (make-field "NTP time sync" 'menu "Run as daemon"
                       (map cdr %ntp-policies))
           ;; The server list is a table: order is the order they are tried
           ;; in, so up/down edit the answer (docs/pages.md, page 1).
           (make-table "NTP servers"
                       (list (list "Server" 'text))
                       '(add remove up down)
                       '(("0.pool.ntp.org")
                         ("1.pool.ntp.org")))))
    ((storage)
     ;; docs/pages.md page 4.  Sections carry the operator's mental model:
     ;; the system disk, then additional disks, then their partitions, then
     ;; consent.  Additional disks and their partitions are two tables because
     ;; contract.md's storage.mounts is two levels — a disk owning partitions —
     ;; and a flat table cannot say which disk a partition belongs to.
     (let* ((labels (disk-labels))
            (default-disk (if (pair? labels) (car labels) "no disk found")))
       (list (make-section "System disk")
             (make-field "Target disk" 'menu default-disk labels)
             (make-field "Layout" 'menu "standard partitions"
                         '("standard partitions" "LVM"))
             (make-field "Partition table" 'menu "gpt" '("gpt" "msdos"))
             (make-field "Root filesystem" 'menu (fs-default) (fs-names))
             (make-field "ESP size (MiB, EFI only)" 'menu 1024
                         '(512 1024 2048 "custom (type a value)"))
             (make-field "Swap size (MiB, 0 = none)" 'menu 0
                         (list 0 1024 2048 4096 8192 "custom (type a value)"))
             (make-field "Encrypt root" 'menu "no" '("no" "yes (LUKS1)"))
             (make-field "Root mount options" 'text "" '())

             (make-section "Additional disks")
             (make-table "Disks"
                         (list (list "Device" 'text)
                               (list "Erase" 'check)
                               (list "Table type" 'menu '("gpt" "msdos")))
                         '(add edit remove)
                         '()
                         ;; The row page: what a disk owns besides its identity.
                         (list (list "Device" 'text)
                               (list "Erase" 'check)
                               (list "Table type" 'menu '("gpt" "msdos"))))

             (make-section "Partitions on additional disks")
             (make-table "Partitions"
                         (list (list "Disk" 'text)
                               (list "Mount point" 'text)
                               (list "Filesystem" 'menu (fs-names))
                               (list "Size (MiB, 0 = rest)" 'text))
                         '(add edit remove up down)
                         '()
                         (list (list "Disk" 'text)
                               (list "Mount point" 'text)
                               (list "Filesystem" 'menu (fs-names))
                               (list "Size (MiB, 0 = rest)" 'text)
                               (list "Options" 'text)
                               (list "Encrypt" 'check)))

             (make-section "Consent")
             ;; Erase is one consent naming one disk: contract.md carries a
             ;; single boolean for `disk', and a consent that covers several
             ;; disks is an accident waiting to happen.
             (make-field "Erase the target disk" 'check #f '()))))
    ((source)
     ;; Four tables, the shape YaST gives its software repositories
     ;; (docs/pages.md, page 2), grouped the way an operator thinks about them:
     ;; where packages come from, which channels pin the distribution, what is
     ;; trusted, and what gets in the way of reaching any of it.
     (list (make-section "Where packages come from")
           (make-table "Substitute services"
                       (list (list "Name" 'text)
                             (list "URL" 'text)
                             (list "Kind" 'menu
                                   '("official" "mirror" "builder"))
                             (list "Key" 'text))
                       '(add edit remove up down test)
                       '(("sjtu" "https://mirror.sjtu.edu.cn/guix" "mirror" "")
                         ("ci" "https://ci.guix.gnu.org" "official" ""))
                       ;; The row page: the key, which only a builder needs.
                       (list (list "Name" 'text)
                             (list "URL" 'text)
                             (list "Kind" 'menu
                                   '("official" "mirror" "builder"))
                             (list "Key" 'text)))
           (make-section "Channels")
           (make-table "Channels"
                       (list (list "Channel" 'text)
                             (list "Pin" 'text)
                             (list "Resolved" 'text))
                       '(add remove)
                       '())
           (make-section "What is trusted")
           (make-table "TLS certificates"
                       (list (list "Name" 'text)
                             (list "Source" 'menu '("file" "url" "media"))
                             (list "Subject" 'text))
                       '(add remove)
                       '())
           (make-section "Proxy")
           (make-field "HTTP proxy (empty for none)" 'text "" '())
           (make-field "no_proxy (comma separated)" 'text "" '())))
    ((desktop)
     ;; The page collects the environments and nothing else: moving on is
     ;; Next's job.  An `action` control is for a page that must act to be
     ;; passed (Review's confirm, Install's start), not for paging — a
     ;; "Continue" button here was a second, redundant way forward.
     (map (lambda (name) (make-field name 'check #f '()))
          '("GNOME" "Xfce" "MATE" "KDE Plasma" "Sway" "i3")))
    ((software)
     ;; docs/pages.md page 6: the profile is DERIVED, not chosen.  The desktop
     ;; page already decides it (an environment chosen means desktop), so this
     ;; page shows that decision read-only and offers one escape hatch —
     ;; custom, for an operator who wants to control the package list by hand.
     ;; Two places writing `profile` is exactly how the two came to disagree.
     (list (make-field "Profile (from the Desktop page)" 'note
                       (string-append
                        (if (zero? (wizard-language wizard)) "" "")
                        (profile-from-answers (wizard-answers wizard)))
                       '())
           (make-field "Custom package set" 'check #f '())
           (make-field "Package groups (one per line)" 'text "" '())
           (make-field "Extra packages (one per line)" 'text "" '())
           (make-field "Manifest file (empty for none)" 'text "" '())))
    ((boot)
     (list (make-field "Bootloader" 'menu
                       (symbol->string (firmware-bootloader))
                       %bootloaders)
           (make-field "Kernel package" 'menu "linux-libre" %kernels)
           (make-field "Kernel arguments (one per line)" 'text "" '())
           (boot-timeout-field)
           (make-field "Serial console" 'menu "no" '("no" "yes (ttyS0)"))
           (make-field "Update firmware NVRAM" 'menu "yes" '("yes" "no"))))
    ((network)
     ;; docs/pages.md page 7.  The probe answers first: the interfaces, their
     ;; kind, whether a carrier is up, and what addressing they already have.
     ;;
     ;; The table is a LIST, not a form: it shows what identifies a connection
     ;; and lets the operator start from what the machine already has.  The
     ;; addresses, DNS, credentials and 802.1X settings belong to the row's
     ;; own detail page, opened by `edit` — docs/pages.md, "Tables".
     (let* ((report (interface-report))
            (marked (let loop ((rows report))
                      (cond ((null? rows) #f)
                            ((equal? (cadddr (car rows)) "yes") (car (car rows)))
                            (else (loop (cdr rows))))))
            ;; Summary cells: interface, kind, method, role.  Detail cells:
            ;; security, SSID, address, gateway, DNS, then the row's own EAP.
            (rows (map (lambda (row)
                         (list (car row)                      ; summary
                               (cadr row)                     ; summary
                               "dhcp"                         ; summary
                               (if (equal? (car row) marked)  ; summary
                                   "management" "member")
                               "none"                         ; detail: security
                               ""                             ; detail: SSID
                               ""                             ; detail: passphrase
                               #f                             ; detail: remember
                               (if (equal? (cadddr row) "yes")
                                   (car (interface-addresses (car row)))
                                   "")                        ; detail: address
                               (if (equal? (cadddr row) "yes")
                                   (read-file-or-default-gateway)
                                   "")                        ; detail: gateway
                               ""                             ; detail: DNS
                               "PEAP" "MSCHAPv2" "" "" "" "" "")) ; detail: EAP
                       report)))
       (list (make-field "Host name" 'text
                         (read-file-or "/etc/hostname" "gradus") '())
             (make-table "Connections"
                         ;; What the operator scans: which interface, what
                         ;; kind, how it is addressed, whether it is the one
                         ;; the installer is reachable through.
                         (list (list "Interface" 'menu (map car report))
                               (list "Kind" 'text)
                               (list "Method" 'menu '("dhcp" "static" "disabled"))
                               (list "Role" 'menu '("member" "management")))
                         '(add edit remove up down test)
                         rows
                         ;; Everything else lives on the row's page.
                         (list (list "Security" 'menu
                                     '("none" "wpa-psk" "wpa-eap"))
                               (list "SSID" 'text)
                               (list "Passphrase" 'secret)
                               (list "Remember credentials" 'check)
                               (list "Address" 'text)
                               (list "Gateway" 'text)
                               (list "DNS" 'text)
                               (list "EAP method" 'menu
                                     '("PEAP" "TTLS" "TLS" "PWD"))
                               (list "EAP inner" 'menu '("MSCHAPv2" "GTC" "PAP"))
                               (list "EAP identity" 'text)
                               (list "EAP anonymous" 'text)
                               (list "EAP password" 'secret)
                               (list "EAP client cert" 'text)
                               (list "EAP CA cert" 'text))))))
    ((users)
     (list (make-field "User name" 'text "user" '())
           (make-field "User password" 'password "" '())
           (make-field "Repeat user password" 'password "" '())
           (make-field "Root password" 'password "" '())
           (make-field "Repeat root password" 'password "" '())
           (make-field "Root login over SSH" 'menu "disabled"
                       (map car %root-ssh-policies))
           ;; Authorised keys as a table (docs/pages.md, page 8): a key may
           ;; arrive as text, from a file or from a URL, and the page shows
           ;; where each one lands.  Order is irrelevant to keys, so no up/down.
           (make-table "Authorised SSH keys"
                       (list (list "Source" 'menu '("text" "file" "url"))
                             (list "Where" 'menu '("user" "root"))
                             (list "Key" 'text))
                       '(add remove)
                       '())))
    ((review)
     ;; The settings screen: one summary block per page, then two actions
     ;; that belong to no page (docs/pages.md, "The settings screen").
     (append
      (map (lambda (block)
             (make-summary (car block) (cadr block) (caddr block)))
           (summary-blocks (wizard-answers wizard) (wizard-language wizard)))
      (list (make-field "View declaration" 'action #f '())
            (make-field "Install" 'action #f '()))))
    (else '())))

;;; Answer-writing.  VALUES is a list of values in `page-fields' order — the
;;; order the console front end reads them in — so both front ends agree by
;;; construction.  Missing values fall back to the same defaults the console
;;; offers.

(define (%at values index fallback)
  (if (< index (length values))
      (let ((value (list-ref values index)))
        (if (and (string? value) (string-null? value)) fallback value))
      fallback))

(define (%lines text)
  "Split TEXT into non-empty trimmed lines: the convention for every
one-per-line field."
  (filter (lambda (s) (not (string-null? s)))
          (map string-trim-both (string-split (or text "") #\newline))))

(define (%policy-symbol label)
  (let ((entry (find (lambda (e) (string=? (cdr e) label)) %ntp-policies)))
    (if entry (car entry) 'daemon)))

;; The locale page writes four keys.  Spelling the pair list separately from
;; the three simple ones would bury what matters: ntp is a policy plus,
;; sometimes, servers — both halves, written together below.

(define (page-apply-locale wizard values)
  (let* ((policy (%policy-symbol (%at values 3 "Run as daemon")))
         ;; The NTP servers arrive as table rows: one cell each, in the order
         ;; the operator put them, which is the order they are tried in.
         (servers (filter (lambda (s) (not (string-null? s)))
                          (map (lambda (row) (%at row 0 ""))
                               (or (%at values 4 '()) '())))))
    (wizard-next
     (wizard-set
      (wizard-set (wizard-set (wizard-set wizard 'keyboard (%at values 0 "us"))
                              'timezone (%at values 1 "UTC"))
                  'locale (%at values 2 "en_US.utf8"))
      'ntp (append (list (cons 'policy policy))
                   (if (eq? policy 'daemon)
                       (list (cons 'servers servers))
                       '()))))))

(define (additional-disks mount-rows system-disk)
  "The mount table's rows as contract.md's storage.mounts: additional disks,
each with its own consent and its partitions.

The page's table collects mount points, and the system disk's own mount points
are already described by disk/root-size/filesystem/swap-size, so only rows
naming a different device contribute.  A row whose first cell is not a device
path is a mount point on the system disk and adds nothing."
  (let ((by-device (make-hash-table)))
    (for-each
     (lambda (row)
       (let* ((device (%at row 0 ""))
              (mount-point (%at row 1 ""))
              (filesystem (%at row 2 (fs-default)))
              (size (value->integer (%at row 3 0) 0)))
         ;; Only a row that names a device can become an additional disk.
         (when (and (string? device)
                    (string-prefix? "/dev/" device)
                    (not (equal? device system-disk))
                    (not (string-null? device)))
           (let ((entry (assoc-ref by-device device)))
             (hashq-set!
              by-device device
              (cons (cons 'mount-point
                          (if (string-null? mount-point) "/" mount-point))
                    (append (list (cons 'size size)
                                  (cons 'filesystem filesystem))
                            entry)))))))
     mount-rows)
    (hash-map->list
     (lambda (device partitions)
       (list (cons 'device device)
             ;; Consent is per disk: a disk the operator listed is a disk
             ;; they asked to be written.
             (cons 'erase #t)
             (cons 'table-type 'gpt)
             (cons 'partitions (reverse partitions))))
     by-device)))

(define (page-apply-storage wizard values)
  ;; Values are in page-fields order, sections included.  A section occupies
  ;; its slot with an empty value, so the offsets below are the positions the
  ;; page actually emits (docs/pages.md, "Sections"):
  ;;
  ;;   0 section "System disk"
  ;;   1 disk   2 layout   3 table   4 filesystem   5 esp   6 swap
  ;;   7 encrypt          8 root mount options
  ;;   9 section "Additional disks"         10 disks table
  ;;  11 section "Partitions on additional disks"  12 partitions table
  ;;  13 section "Consent"                  14 erase
  (let* ((labels (disk-labels))
         (chosen (%at values 1 (if (pair? labels) (car labels) "")))
         (index (or (list-index (lambda (l) (equal? l chosen)) labels) 0))
         (entries (whole-disks))
         (disk (if (< index (length entries))
                   (disk-name (list-ref entries index))
                   ""))
         (mode (if (equal? (%at values 2 "standard partitions") "LVM")
                   'lvm 'simple))
         (table (if (equal? (%at values 3 "gpt") "msdos") 'msdos 'gpt))
         (filesystem (%at values 4 (fs-default)))
         (encrypt? (equal? (%at values 7 "no") "yes (LUKS1)"))
         (disks (or (%at values 10 '()) '()))
         (partitions (or (%at values 12 '()) '()))
         (erase-raw (%at values 14 #f))
         (erase? (if (string? erase-raw)
                     (member erase-raw '("yes" "on" "true"))
                     (and erase-raw #t)))
         (answer (storage-answers mode disk
                                  #:esp-size (value->integer (%at values 5 1024) 1024)
                                  #:swap-size (value->integer (%at values 6 0) 0)
                                  ;; The root's size is no longer a field of its
                                  ;; own: the system disk takes the rest, which
                                  ;; is what contract.md means by 0.
                                  #:root-size 0
                                  #:filesystem filesystem
                                  #:table-type table
                                  #:options (%at values 8 ""))))
    (wizard-next
     (wizard-set wizard 'storage
                 (append answer
                         (if encrypt?
                             (list (cons 'encryption
                                         (list (cons 'mode 'luks)
                                               (cons 'name "cryptroot"))))
                             '())
                         ;; Two tables, two levels: a disk carries its own
                         ;; consent and table type, and the partitions that
                         ;; name it are its own (contract.md, storage.mounts).
                         (list (cons 'mounts
                                     (disks->mounts disks partitions
                                                    (%at values 1 ""))))
                         ;; One consent, one disk.
                         (list (cons 'erase (if erase? #t #f))))))))

(define (disks->mounts disks partitions system-disk)
  "DISKS and PARTITIONS as contract.md's storage.mounts: one entry per disk,
each with its erase flag, table type and the partitions that name it.

A disk row is (Device Erase Table-type); a partition row is (Disk Mount-point
Filesystem Size) followed by its detail cells.  A partition whose Disk cell
names no disk row is dropped rather than invented — the page reports it, the
answer does not guess."
  (map (lambda (disk-row)
         (let* ((device (%at disk-row 0 ""))
                (erase-raw (%at disk-row 1 #f))
                (erase? (if (string? erase-raw)
                            (and (member erase-raw '("yes" "on" "true")) #t)
                            (and erase-raw #t)))
                (table-type (if (equal? (%at disk-row 2 "gpt") "msdos")
                                'msdos 'gpt))
                (mine (filter (lambda (row) (equal? (%at row 0 "") device))
                              partitions)))
           (list (cons 'device device)
                 (cons 'erase erase?)
                 (cons 'table-type table-type)
                 (cons 'partitions
                       (map (lambda (row)
                              (append
                               (list (cons 'mount-point (%at row 1 "/"))
                                     (cons 'filesystem (%at row 2 (fs-default))))
                               (let ((size (value->integer (%at row 3 0) 0)))
                                 (if (positive? size)
                                     (list (cons 'size size))
                                     '()))
                               (let ((options (%at row 4 "")))
                                 (if (string-null? options)
                                     '()
                                     (list (cons 'options options))))
                               (let ((enc (%at row 5 #f)))
                                 (if (if (string? enc)
                                         (member enc '("yes" "on" "true"))
                                         (and enc #t))
                                     (list (cons 'encrypt #t))
                                     '()))
                               ;; The seventh detail cell marks the partition
                               ;; as the home of the /gnu directory; a fresh
                               ;; partition earns the mark, an adopted one
                               ;; keeps whatever gnu/ it already holds.
                               (let ((gnu (%at row 6 #f)))
                                 (if (if (string? gnu)
                                         (member gnu '("yes" "on" "true"))
                                         (and gnu #t))
                                     (list (cons 'gnu-directory #t))
                                     '()))))
                            mine)))))
       disks))

(define (page-apply-source wizard values)
  ;; Values are in page-fields order, sections included (docs/pages.md,
  ;; "Sections"):
  ;;   0 section   1 substitutes   2 section   3 channels
  ;;   4 section   5 certificates  6 section   7 proxy   8 no_proxy
  (let* ((service-rows (%at values 1 '()))
         (channel-rows (%at values 3 '()))
         (certificate-rows (%at values 5 '()))
         (proxy (%at values 7 ""))
         (no-proxy (%at values 8 ""))
         ;; Each row is (Name URL Kind Key) as the table collected it.  The
         ;; kind the operator chose is what they said it was; nothing is
         ;; guessed from the URL.
         (services (map (lambda (row)
                          (let ((name (%at row 0 ""))
                                (url (%at row 1 ""))
                                (kind (%at row 2 "official"))
                                (key (%at row 3 "")))
                            (append
                             (list (cons 'name name)
                                   (cons 'url url)
                                   (cons 'kind (string->symbol kind)))
                             (if (string-null? key)
                                 '()
                                 (list (cons 'key key))))))
                        service-rows))
         (channels (map (lambda (row)
                          (list (cons 'channel (%at row 0 ""))
                                (cons 'pin (%at row 1 ""))))
                        channel-rows))
         (certificates (map (lambda (row)
                              (list (cons 'name (%at row 0 ""))
                                    (cons 'source
                                          (string->symbol (%at row 1 "file")))
                                    (cons 'subject (%at row 2 ""))))
                            certificate-rows)))
    (wizard-next
     (wizard-set
      (wizard-set wizard 'source
                  (append (list (cons 'substitute-services services))
                          (if (null? channels) '() (list (cons 'channels channels)))
                          (if (null? certificates)
                              '()
                              (list (cons 'tls-certificates certificates)))))
      'proxy (let ((hosts (filter (lambda (s) (not (string-null? s)))
                                  (map string-trim-both
                                       (string-split no-proxy #\,)))))
               (cond ((string-null? proxy) #f)
                     ((null? hosts)
                      ;; answers.scm wants an association list, not a bare
                      ;; URL: both readers call assq-ref on it.
                      (list (cons 'http proxy) (cons 'https proxy)))
                     (else
                      (list (cons 'http proxy) (cons 'https proxy)
                            (cons 'no-proxy hosts)))))))))

(define (page-apply-desktop wizard values)
  ;; values: one flag per environment in `page-fields' order.
  ;;
  ;; The answer shape is contract.md's (desktop (environments . (...))), the
  ;; same shape the console path writes.  A bare list here made answers.scm
  ;; refuse the whole install with "desktop must be an association list" —
  ;; at the Confirm button, long after the page was left.
  (let* ((symbols '(gnome xfce mate plasma sway i3))
         (flags (take (append values (make-list (length symbols) #f))
                      (length symbols)))
         ;; A checkbox arrives as "yes"/"no" over the wire and as #t/#f from
         ;; the console.  "no" is a non-empty string and therefore true in
         ;; Scheme, so the value has to be READ, not tested — otherwise every
         ;; environment is chosen and the profile disagrees with the answer.
         (ticked? (lambda (value)
                    (cond ((boolean? value) value)
                          ((string? value) (equal? value "yes"))
                          (else (and value #t)))))
         (chosen (filter-map (lambda (flag symbol)
                               (and (ticked? flag) symbol))
                             flags symbols)))
    (wizard-next
     (let ((w (wizard-set wizard 'desktop
                          (list (cons 'environments chosen)))))
       (wizard-set w 'profile (if (null? chosen) "headless" "desktop"))))))

(define (profile-from-answers answers)
  "The profile the answers imply (docs/pages.md, page 6).

`desktop` when the Desktop page chose an environment, `headless` when it chose
none.  This is the ONE place the profile is decided: the desktop page records
the environments and this function reads them.  Two pages writing `profile` is
how they came to disagree.

`custom` is a value of the contract, not a state this derivation invents: an
answer file may say it, and the page shows it as such, but choosing it in the
browser is a decision about the package list, which that page expresses
through the groups and the extra names themselves."
  (let* ((declared (assq-ref answers 'profile))
         (envs (let ((desktop (assq-ref answers 'desktop)))
                 (and desktop (assq-ref desktop 'environments)))))
    (if (equal? declared "custom")
        "custom"
        (if (pair? envs) "desktop" "headless"))))

(define (page-apply-software wizard values)
  ;; Values in page-fields order (docs/pages.md, page 6):
  ;;   0 the derived profile, a note and never a setting
  ;;   1 the custom switch   2 package groups   3 extra packages   4 manifest
  ;;
  ;; The profile is NOT read from this page: it is derived from the Desktop
  ;; page's choice, and this page only records whether the operator asked for
  ;; a custom package set.  The manifest belongs to the software answer —
  ;; %known-keys admits no top-level manifest, and check-software validates it
  ;; inside.
  (let* ((custom-raw (%at values 1 #f))
         (custom? (if (string? custom-raw)
                      (equal? custom-raw "yes")
                      (and custom-raw #t)))
         (software (list (cons 'package-groups (%lines (%at values 2 "")))
                         (cons 'extra-packages (%lines (%at values 3 "")))
                         (cons 'manifest
                               (let ((m (%at values 4 "")))
                                 (if (string-null? m) #f m)))))
         ;; The profile follows the Desktop page unless the operator asked for
         ;; a custom package set; `custom' is the contract's word for that, and
         ;; it is the only case where this page decides it.
         (profile (cond (custom? "custom")
                        ((pair? (let ((d (assq-ref (wizard-answers wizard)
                                                   'desktop)))
                                  (and d (assq-ref d 'environments))))
                         "desktop")
                        (else "headless"))))
    (wizard-next
     (wizard-set (wizard-set wizard 'software software)
                 'profile profile))))

(define (value->integer value fallback)
  "VALUE as an integer.  A value that crossed the wire arrives as a string,
even when the menu offered numbers: the console path kept it an integer, and
the web path must not hand Guile a string where a number belongs."
  (cond ((integer? value) value)
        ((string? value)
         (or (string->number (string-trim-both value)) fallback))
        ((number? value) (inexact->exact value))
        (else fallback)))

(define %wait-indefinitely "Wait indefinitely")

(define (boot-timeout-field)
  (make-field "Menu timeout (s)" 'menu 5 (list 0 3 5 10 30 %wait-indefinitely)))

(define (boot-timeout-value value)
  (if (equal? value %wait-indefinitely) -1 (value->integer value 5)))

(define (page-apply-boot wizard values)
  ;; values: bootloader, kernel package, kernel arguments, menu timeout,
  ;; serial console, NVRAM update.  All six belong to the `boot' answer.
  (let* ((serial? (equal? (%at values 4 "no") "yes (ttyS0)"))
         (boot (append
                (list (cons 'bootloader
                            (string->symbol
                             (%at values 0 (symbol->string (firmware-bootloader)))))
                      (cons 'kernel (string->symbol (%at values 1 "linux-libre")))
                      (cons 'extra-kernel-arguments (%lines (%at values 2 "")))
                      ;; Numbers stay numbers: the wire carries text, so the
                      ;; page is where the type is put back.
                      (cons 'timeout (boot-timeout-value (%at values 3 5)))
                      (cons 'update-nvram (not (equal? (%at values 5 "yes") "no"))))
                (if serial?
                    (list (cons 'terminal-outputs '(console serial))
                          (cons 'terminal-inputs '(serial)))
                    '()))))
    (wizard-next (wizard-set wizard 'boot boot))))

(define (page-apply-network wizard values)
  ;; values: host name, then the connections table (docs/pages.md, page 7).
  ;;
  ;; A row is its summary cells followed by its detail cells: interface,
  ;; kind, method, role, then security, SSID, address, gateway, DNS and the
  ;; row's own EAP settings.  The summary is what the table shows; the detail
  ;; is what the row's page collects.  One row is always the whole record.
  ;;
  ;; The answer keeps contract.md's single (network ...): the row marked as
  ;; the management connection becomes it.  Nothing here picks "the first
  ;; row"; that would be choosing a network on the operator's behalf.
  (let* ((host (or (%at values 0 "gradus") "gradus"))
         (rows (or (%at values 1 '()) '()))
         (marked (find (lambda (row) (equal? (%at row 3 "member") "management"))
                       rows)))
    (if (not marked)
        ;; Nothing is marked: stay on this page rather than choosing for the
        ;; operator.  A wizard that does not advance is what "the page
        ;; requires a marked row before it will continue" means.
        wizard
        (let* ((interface (%at marked 0 "eth0"))
               (kind (%at marked 1 "ethernet"))
               (method (%at marked 2 "dhcp"))
               (security (%at marked 4 "none"))
               (ssid (%at marked 5 ""))
               (passphrase (%at marked 6 ""))
               (remember (let ((value (%at marked 7 #f)))
                           (cond ((boolean? value) value)
                                 ((string? value)
                                  (member value '("yes" "on" "true")))
                                 (else (and value #t)))))
               (address (%at marked 8 ""))
               (gateway (%at marked 9 ""))
               (dns (%at marked 10 ""))
               (network
                (append
                 (list (cons 'management (string->symbol method))
                       (cons 'interface interface))
                 ;; kind is a property of the interface, not a choice made on
                 ;; this page: it travels so the declaration and the keyfile
                 ;; can tell a wired connection from a wireless one.
                 (if (and (string? kind) (not (string-null? kind)))
                     (list (cons 'kind (string->symbol kind)))
                     '())
                 ;; Address and gateway belong to static networking and to
                 ;; nothing else: answers.scm refuses them next to dhcp.
                 (if (equal? method "static")
                     (list (cons 'address address)
                           (cons 'gateway gateway))
                     '())
                 ;; DNS belongs to static addressing, like the address and the
                 ;; gateway: the target's dhcpcd takes its resolver from its
                 ;; own lease, so a detected one would be this machine's, not
                 ;; the target's — answers.scm refuses it next to dhcp.
                 (if (and (equal? method "static") (not (string-null? dns)))
                     (list (cons 'name-servers
                                 (filter (lambda (s) (not (string-null? s)))
                                         (map string-trim-both
                                              (string-split dns #\space)))))
                     '())
                 (if (and (member security '("wpa-psk" "wpa-eap"))
                          (not (string-null? ssid)))
                     (list (cons 'ssid ssid))
                     '())
                 (if (member security '("wpa-psk" "wpa-eap"))
                     (list (cons 'security (string->symbol security)))
                     '())
                 ;; The passphrase is a secret: it stays in the answer for the
                 ;; live installer, and the declaration never sees it.
                 (if (and (equal? security "wpa-psk")
                          (not (string-null? passphrase)))
                     (list (cons 'passphrase passphrase))
                     '())
                 ;; Off by default (docs/contract.md): omitting the key is the
                 ;; same statement and keeps old answers readable.
                 (if (and remember (member security '("wpa-psk" "wpa-eap")))
                     (list (cons 'persist-credentials #t))
                     '())))
               ;; 802.1X belongs to the row that carries it.
               (eap (and (equal? security "wpa-eap")
                         (let ((eap-method (%at marked 11 "PEAP"))
                               (eap-inner (%at marked 12 "MSCHAPv2"))
                               (identity (%at marked 13 ""))
                               (anonymous (%at marked 14 ""))
                               (password (%at marked 15 ""))
                               (client-cert (%at marked 16 ""))
                               (ca (%at marked 17 "")))
                           (append
                            (list (cons 'eap-method (string->symbol eap-method))
                                  (cons 'eap-inner (string->symbol eap-inner))
                                  (cons 'identity identity))
                            (if (string-null? anonymous) '()
                                (list (cons 'anonymous-identity anonymous)))
                            (if (string-null? password) '()
                                (list (cons 'password password)))
                            (if (string-null? client-cert) '()
                                (list (cons 'client-certificate client-cert)))
                            ;; An empty CA means "the server is not verified",
                            ;; which the page states.  It is a value.
                            (list (cons 'ca-certificate
                                        (if (string-null? ca) #f ca))))))))
          (wizard-next
           (wizard-set
            (wizard-set wizard 'host-name host)
            'network
            (if eap (append network (list (cons 'eap eap))) network)))))))

(define (page-apply-users wizard values)
  ;; values: name, password, password again, root password, root password
  ;; again, root ssh policy, then the authorised-keys table.  The repeats are
  ;; compared here so that no front end can skip the check.
  (let* ((name (%at values 0 "user"))
         (password (%at values 1 ""))
         (password-again (%at values 2 ""))
         (root (%at values 3 ""))
         (root-again (%at values 4 ""))
         (policy (or (cdr (assoc (%at values 5 "disabled") %root-ssh-policies))
                     'disabled))
         ;; The key table's rows: (Source Where Key).  A key is either
         ;; authorised for the user or for root; the page shows which, and
         ;; the answer keeps them apart rather than merging them (#106).
         (key-rows (or (%at values 6 '()) '()))
         (root-keys (filter (lambda (s) (not (string-null? s)))
                            (map (lambda (row) (%at row 2 ""))
                                 (filter (lambda (row)
                                           (equal? (%at row 1 "user") "root"))
                                         key-rows))))
         (user-keys (filter (lambda (s) (not (string-null? s)))
                            (map (lambda (row) (%at row 2 ""))
                                 (filter (lambda (row)
                                           (equal? (%at row 1 "user") "user"))
                                         key-rows))))
         (s (salt)))
    (unless (equal? password password-again)
      (error "the two user passwords do not match"))
    (unless (equal? root root-again)
      (error "the two root passwords do not match"))
    (let ((w (wizard-set wizard 'users
                         (list (append (list (cons 'name name)
                                             (cons 'group "users")
                                             (cons 'password (crypt password s)))
                                       ;; A key the row gave the user belongs
                                       ;; on the user's entry (#106); an
                                       ;; empty list is no answer, and the
                                       ;; renderer skips an absent ssh-keys.
                                       (if (null? user-keys)
                                           '()
                                           (list (cons 'ssh-keys
                                                       user-keys))))))))
      (wizard-next
       (wizard-set
        (wizard-set (wizard-set w 'root-password (crypt root s))
                    'root-ssh policy)
        'root-ssh-keys root-keys)))))

(define (page-apply step wizard values)
  "The wizard that results from submitting VALUES to STEP.  The answer shape
is decided here, so no front end can get it wrong."
  (case step
    ((language)
     (let ((entry (assoc (%at values 0 "English") %interface-languages)))
       (wizard-next (wizard-set-language wizard (if entry (cdr entry) 1)))))
    ((locale) (page-apply-locale wizard values))
    ((storage) (page-apply-storage wizard values))
    ((source) (page-apply-source wizard values))
    ((desktop) (page-apply-desktop wizard values))
    ((software) (page-apply-software wizard values))
    ((boot) (page-apply-boot wizard values))
    ((network) (page-apply-network wizard values))
    ((users) (page-apply-users wizard values))
    (else wizard)))
