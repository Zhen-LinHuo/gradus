;;; gradus/tui.scm — the console front-end.  It drives the same wizard core a
;;; future Web front-end will drive, so the pages stay identical.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(define-module (gradus tui)
  #:use-module (ncurses curses)
  #:use-module (gradus answers)
  #:use-module (gradus config)
  #:use-module (gradus fs)
  #:use-module (gradus package-groups)
  #:use-module (gradus install)
  #:use-module (gradus pages)
  #:use-module (gradus render)
  #:use-module (gradus review)
  #:use-module (gradus storage)
  #:use-module (gnu system shadow)
  #:use-module (gradus utils)
  #:use-module (gradus wizard)
  #:use-module (ice-9 format)
  #:use-module (ice-9 rdelim)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-13)
  #:export (run-tui))

;; The input model follows the guile-ncurses manual: `cbreak!' makes single
;; characters available immediately, and `getnstr' does the line editing,
;; returning when <NL>, <CR> or <EOF> arrives.  Nothing here needs `raw!'.

(define %strings
  (list
   '((title . "Gradus 安装向导") (step . "步骤")
     (lang . "界面语言")
     (source . "安装源") (substitute . "Substitute 源地址")
     (proxy . "HTTP 代理（可留空）") (disks . "检测到的磁盘")
     (storage . "存储") (disk . "目标磁盘") (mode . "布局方式")
     (esp-size . "ESP 大小 (MiB)") (swap-size . "swap 大小 (MiB，0=不建)")
     (root-size . "root 大小 (MiB，0=剩余全部)")
     (encrypt . "加密 root？(y/n，使用 LUKS1)")
     (passphrase . "加密口令") (passphrase-again . "再输一次")
     (users . "用户") (username . "用户名")
     (password . "用户密码") (password-again . "再输一次")
     (root-password . "root 密码")
     (timezone . "时区") (locale . "语言区域")
     (keyboard . "键盘布局") (ntp . "启用 NTP 对时？(y/n)")
     (bootloader . "引导器") (timeout . "菜单等待秒数")
     (kernel-args . "额外内核参数（空格分隔）")
     (packages . "额外软件包（空格分隔，可留空）")
     (hostname . "主机名") (management . "网络管理方式")
     (net-kind . "连接类型 (ethernet/wireless)")
     (net-security . "安全方式 (none/wpa-psk/wpa-eap)")
     (net-ssid . "无线网络名称 (SSID)")
     (net-passphrase . "无线口令")
     (net-remember . "安装后保留凭据？")
     (net-bands . "加密口令与 EAP 口令默认只用于本次安装")
     (back . "[b] 返回上一步")
     (review . "确认") (confirm . "开始安装？(y/n)")
     (save-config . "保存配置到目录")
     (save-where . "目录")
     (saved . "已保存")
     (installing . "正在安装，请勿关机……") (done . "安装完成")
     (choose . "输入序号后回车")
     (simple . "标准分区") (lvm . "LVM"))
   '((title . "Gradus installer") (step . "step")
     (lang . "Interface language")
     (source . "Installation source") (substitute . "Substitute server URL")
     (proxy . "HTTP proxy (may be empty)") (disks . "Disks found")
     (storage . "Storage") (disk . "Target disk") (mode . "Layout")
     (esp-size . "ESP size (MiB)") (swap-size . "Swap size (MiB, 0 = none)")
     (root-size . "Root size (MiB, 0 = rest of disk)")
     (encrypt . "Encrypt root? (y/n, uses LUKS1)")
     (passphrase . "Passphrase") (passphrase-again . "Again")
     (users . "User") (username . "User name")
     (password . "User password") (password-again . "Again")
     (root-password . "Root password")
     (timezone . "Timezone") (locale . "Locale")
     (keyboard . "Keyboard layout") (ntp . "Enable NTP time sync? (y/n)")
     (bootloader . "Bootloader") (timeout . "Menu timeout (seconds)")
     (kernel-args . "Extra kernel arguments (space separated)")
     (packages . "Extra packages (space separated, may be empty)")
     (hostname . "Host name") (management . "Network management")
     (net-kind . "Connection kind (ethernet/wireless)")
     (net-security . "Security (none/wpa-psk/wpa-eap)")
     (net-ssid . "Wireless network name (SSID)")
     (net-passphrase . "Wireless passphrase")
     (net-remember . "Keep credentials after installation?")
     (net-bands . "The passphrase and EAP password are live-only by default")
     (back . "[b] back")
     (review . "Review") (confirm . "Start the installation? (y/n)")
     (save-config . "Save the configuration to a directory")
     (save-where . "Directory")
     (saved . "Saved")
     (installing . "Installing; do not power off…")
     (done . "Installation finished")
     (choose . "Type a number and press Enter")
     (simple . "Standard partitions") (lvm . "LVM"))))

(define (tr wizard key)
  "The string for KEY in the language the wizard has chosen."
  (let* ((lang (wizard-language wizard))
         (table (list-ref %strings (min lang (- (length %strings) 1)))))
    (assq-ref table key)))

;; --------------------------------------------------------------- drawing

(define (put win y x text)
  "Write TEXT at (Y, X) in WIN."
  (addstr win text #:y y #:x x))

(define (frame win wizard)
  "Paint the box, the title and the current step."
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 (format #f " ~a " (tr wizard 'title)))
  (let* ((rows (getmaxy win))
         (previous (wizard-back wizard))
         (hint (if (eq? (wizard-step previous) (wizard-step wizard))
                   "Esc: first page    Ctrl-C: quit"
                   (format #f "Esc: back to ~a    Ctrl-C: quit"
                           (wizard-step previous)))))
    (put win (- rows 2) 2 hint)
    (put win (- rows 1) 2
         (format #f " ~a: ~a " (tr wizard 'step) (wizard-step wizard))))
  (refresh win))

;; ----------------------------------------------------------------- input


;; ------------------------------------------------------------ back handling
;;
;; Every widget asks to go back through %back-handler.  The innermost container
;; decides what "back" means there: a field cancels its edit, a form keeps its
;; values, and only the page loop moves to the previous page.  New widgets get
;; the right behaviour by calling (request-back!) and nothing else.

;; NB: make-parameter treats a procedure argument as a converter, not as the
;; initial value, so the default is #f and the outermost meaning of "back" is
;; applied by REQUEST-BACK! itself.
(define %back-handler (make-parameter #f))

(define (request-back!)
  "Go back one step: whatever the innermost container says that means."
  (let ((handler (%back-handler)))
    (if handler (handler) (throw 'gradus-back #t))))

(define (call-with-back-handler handler thunk)
  "Run THUNK with HANDLER as the meaning of \"back\" for its widgets."
  (parameterize ((%back-handler handler))
    (thunk)))

(define %back 'gradus-back)

(define (quit!)
  "Abandon the installer; the main loop restores the terminal."
  (throw 'gradus-quit #t))

(define (key-code k)
  "guile-ncurses returns a character for ordinary keys and an integer for the
special ones; compare everything as an integer."
  (if (char? k) (char->integer k) k))

(define (mask chars)
  "The echo for a secret: one star per character."
  (make-list (length chars) #\*))

(define (insert-at chars pos ch)
  (append (take chars pos) (list ch) (drop chars pos)))

(define (delete-before chars pos)
  (if (zero? pos) chars (append (take chars (- pos 1)) (drop chars pos))))

(define (delete-at chars pos)
  (if (>= pos (length chars)) chars
      (append (take chars pos) (drop chars (+ pos 1)))))

(define (draw-line win y x prompt chars pos show?)
  "Paint PROMPT and the text, then put the cursor where the editing is."
  (let* ((shown (if show? chars (mask chars)))
         (len (+ x (string-length prompt) (length chars))))
    (put win y x (string-append prompt (list->string shown)))
    (move win y len)
    (clrtoeol win)
    ;; Place the cursor before refreshing, or the operator never sees it move.
    (move win y (+ x (string-length prompt) pos))
    (refresh win)))

(define (read-line* win y x prompt initial show?)
  "Edit a line: arrows and Home/End move the cursor, Backspace and Delete edit,
Enter accepts, Esc goes back a page, Ctrl-C quits, and `q' on an empty line
also quits.  The default is pre-filled so it can be edited rather than retyped."
  (let loop ((chars (string->list (or initial "")))
             (pos (length (string->list (or initial "")))))
    (draw-line win y x prompt chars pos show?)
    (let ((k (key-code (getch win))))
      (cond ((or (= k 10) (= k 13)) (list->string chars))
            ((= k 27) (request-back!))
            ((= k 3) (quit!))
            ((or (= k KEY_BACKSPACE) (= k 127) (= k 8))
             (loop (delete-before chars pos) (max 0 (- pos 1))))
            ((= k KEY_DC) (loop (delete-at chars pos) pos))
            ((= k KEY_LEFT) (loop chars (max 0 (- pos 1))))
            ((= k KEY_RIGHT) (loop chars (min (length chars) (+ pos 1))))
            ((= k KEY_HOME) (loop chars 0))
            ((= k KEY_END) (loop chars (length chars)))
            ((and (integer? k) (>= k 32) (< k 127))
             (loop (insert-at chars pos (integer->char k)) (+ pos 1)))
            (else (loop chars pos))))))

(define (ask wizard win y label default)
  "Ask for one line, pre-filled with DEFAULT."
  (put win y 2 (format #f "~a (~a)" label default))
  (read-line* win (+ y 1) 2 "> " default #t))

(define* (choose win y label options default-index
                 #:optional (hint-line #t)
                 (hint "(up/down, Enter; Esc back; q quit)"))
  "Pick one of OPTIONS with the arrow keys.  Returns the index.

HINT is the help text.  On a line of its own below the options it costs a
row, which a page carrying a summary above the menu may not have; HINT-LINE
#f puts the same text on the label's line instead, so the help stays and the
row comes back.  HINT #f draws neither."
  (let loop ((selected default-index))
    (put win y 2 (if (and hint (not hint-line))
                      (format #f "~a  ~a" label hint)
                      label))
    (let draw ((items options) (row (+ y 1)) (i 0))
      (unless (null? items)
        (put win row 2 (if (= i selected) "> " "  "))
        (put win row 4 (car items))
        (draw (cdr items) (+ row 1) (+ i 1))))
    (when (and hint hint-line)
      (put win (+ y 2 (length options)) 2 hint))
    (refresh win)
    (let ((k (key-code (getch win))))
      (cond ((or (= k 10) (= k 13)) selected)
            ((= k 27) (request-back!))
            ((= k 3) (quit!))
            ((or (= k KEY_UP) (= k 107))
             (loop (max 0 (- selected 1))))
            ((or (= k KEY_DOWN) (= k 106))
             (loop (min (- (length options) 1) (+ selected 1))))
            ((and (>= k 49) (<= k 57) (<= (- k 49) (- (length options) 1)))
             (loop (- k 49)))
            (else (loop selected))))))

(define (ask-number wizard win y label options default-index)
  "Pick one of OPTIONS; kept for the pages written before the menu widget."
  (choose win y label options default-index))

(define (back? value)
  "Retained for callers that still test a returned value."
  (eq? value %back))

;; ----------------------------------------------------------------- pages

(define (page-language win wizard)
  ;; A text console font holds at most 512 glyphs, so this front-end cannot
  ;; render Chinese at all: offering it would promise something the console
  ;; cannot deliver.  The Chinese strings stay in %strings for the graphical
  ;; and web front-ends.
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 " Gradus ")
  (put win 2 2 "This installer runs in English on a text console.")
  (put win 4 2 "A Chinese interface is available in the graphical and web")
  (put win 5 2 "installers, which are not yet part of this release.")
  (put win 7 2 "Press Enter to continue, q to quit.")
  (read-line* win 9 2 "> " "" #t)
  (wizard-next (wizard-set-language wizard 1)))

(define (ask-password wizard win y label)
  "Ask for a secret: the characters are not echoed."
  (put win y 2 label)
  (read-line* win (+ y 1) 2 "> " "" #f))

(define (replace-at lst i value)
  (append (take lst i) (list value) (drop lst (+ i 1))))

(define (show-value v)
  (cond ((string? v) v) ((symbol? v) (symbol->string v))
        ((eq? v #t) "yes") ((eq? v #f) "no") (else (format #f "~a" v))))

(define (draw-form win title fields selected)
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 (format #f " ~a " title))
  (let loop ((fs fields) (row 4) (i 0))
    (unless (null? fs)
      (let* ((f (car fs))
             (mark (if (= i selected) ">" " "))
             (kind (field-kind f))
             (val (if (eq? kind 'action)
                      ""
                      ;; A note is already a sentence: the label would turn
                      ;; it into `: will create ...' with nothing before the
                      ;; colon.  The marker is a blank so the line reads as
                      ;; prose under the row it explains rather than a field
                      ;; with an empty name.
                      (if (eq? kind 'note)
                          (string-append "  " (show-value (field-value f)))
                      (if (eq? kind 'secret)
                          ;; A secret is shown as stars, never in clear: the
                          ;; form is redrawn on every keystroke and the screen
                          ;; is what a serial console records.
                          (let ((v (show-value (field-value f))))
                            (format #f ": ~a" (make-string (string-length v) #\*)))
                          (format #f ": ~a" (show-value (field-value f))))))))
        (put win row 2
             (if (eq? kind 'note)
                 (format #f "~a~a" mark val)
                 (format #f "~a ~a~a" mark (field-label f) val))))
      (loop (cdr fs) (+ row 1) (+ i 1))))
  (put win (+ 4 (length fields) 2) 2 "j/k or arrows move   Enter choose   Esc back   Ctrl-C quit")
  (refresh win))

(define %cancelled (list 'cancelled))

(define (edit-field win field)
  "Edit one field.  Menus are the default; text is the exception.

Back inside a field cancels that field: the list closes or the edit is dropped,
and the form keeps whatever it had.  Leaving the page takes another back press,
on the form itself."
  (let ((kind (field-kind field)))
    (call-with-back-handler
     (lambda () %cancelled)
     (lambda ()
       (cond
        ((eq? kind 'menu)
         (clear win)
         (box win (acs-vline) (acs-hline))
         (put win 0 2 (format #f " ~a " (field-label field)))
         (let* ((options (map show-value (field-options field)))
                (current (let loop ((o options) (i 0))
                           (cond ((null? o) 0)
                                 ((equal? (car o) (show-value (field-value field))) i)
                                 (else (loop (cdr o) (+ i 1)))))))
           (let ((picked (choose win 3 (field-label field) options current)))
             (if (integer? picked)
                 (list-ref (field-options field) picked)
                 (field-value field)))))
        ((eq? kind 'text)
         (clear win)
         (box win (acs-vline) (acs-hline))
         (put win 0 2 (format #f " ~a " (field-label field)))
         (put win 3 2 "Type a value; Enter accepts.")
         (let ((typed (read-line* win 5 2 "> " (show-value (field-value field)) #t)))
           (if (string? typed) typed (field-value field))))
        ((eq? kind 'secret)
         ;; A secret is never echoed: docs/pages.md, controls.  The value the
         ;; form keeps is the typed text; the page decides what it becomes.
         (clear win)
         (box win (acs-vline) (acs-hline))
         (put win 0 2 (format #f " ~a " (field-label field)))
         (put win 3 2 "Type a value; it is not shown. Enter accepts.")
         (let ((typed (read-line* win 5 2 "> " "" #f)))
           (if (string? typed) typed (field-value field))))
        ((eq? kind 'check)
         ;; A check is a two-state choice; the form's value keeps the
         ;; "yes"/"no" spelling the rest of the pages use.
         (clear win)
         (box win (acs-vline) (acs-hline))
         (put win 0 2 (format #f " ~a " (field-label field)))
         (let ((picked (choose win 3 (field-label field)
                               (list "no" "yes")
                               (if (equal? (show-value (field-value field)) "yes")
                                   1 0))))
           (if (integer? picked) (list-ref '("no" "yes") picked)
               (field-value field))))
        (else (field-value field)))))))

(define (refresh-derived-fields fields)
  "Recompute every note row whose options hold a procedure.

A note is otherwise a constant: `form' carries the field list from one redraw
to the next and only ever replaces the row that was edited, so a hint that
depends on another row's value would go stale the moment that value changed.
A procedure takes the whole field list and returns the text, which is what
lets a hint say what a checkbox just made true."
  (map (lambda (field)
         (if (and (eq? (field-kind field) 'note)
                  (procedure? (field-options field)))
             (field-with-value field ((field-options field) fields))
             field))
       fields))

(define (form win title fields)
  "A page made of rows: move with the arrows, Enter picks a value.  Returns the
fields once an `action' row is activated."
  (let loop ((fields (refresh-derived-fields fields)) (selected 0))
    (draw-form win title fields selected)
    (let ((k (key-code (getch win))))
      (cond ((or (= k KEY_UP) (= k 107))       ; k
             (loop fields (max 0 (- selected 1))))
            ((or (= k KEY_DOWN) (= k 106))     ; j
             (loop fields (min (- (length fields) 1) (+ selected 1))))
            ;; A digit jumps straight to that row: one keystroke is easier to
            ;; get through a serial console than a run of arrows.
            ((and (>= k 49) (<= k 57) (<= (- k 49) (- (length fields) 1)))
             (loop fields (- k 49)))
            ((= k 27) (request-back!))
            ((= k 3) (quit!))
            ;; c: accept the page without walking to its Continue row
            ((and (= k 99)
                  (any (lambda (f) (eq? (field-kind f) 'action)) fields))
             fields)
            ((or (= k 10) (= k 13))
             (let ((f (list-ref fields selected)))
               (if (eq? (field-kind f) 'action)
                   fields
                   (loop (refresh-derived-fields
                          (replace-at fields selected
                                      (field-with-value f (edit-field win f))))
                        selected))))
            (else (loop fields selected))))))

(define (%disk-mib entry)
  "Size of ENTRY in MiB."
  (let ((path (format #f "/sys/block/~a/size" entry)))
    (if (file-exists? path)
        (let ((sectors (call-with-input-file path
                         (lambda (port)
                           (or (string->number (string-trim-both (read-line port))) 0)))))
          (quotient (* sectors 512) (* 1024 1024)))
        0)))

(define (%disk-note entry)
  "Say when a disk is in use, rather than hiding it."
  (let ((dev (disk-name entry)))
    (let ((used (filter (lambda (m) (string-prefix? dev (car m))) (mounted-pairs))))
      (if (pair? used)
          (format #f "   [in use: ~a]" (cdr (car used)))
          ""))))

(define (pick win y label items)
  "Choose one of ITEMS, or type a value of one's own."
  (let* ((options (append items (list "(other - type it)")))
         (n (length options))
         (i (choose win y label options 0)))
    (if (= i (- n 1))
        (begin
          (put win (+ y 3 n) 2 "Value:")
          (read-line* win (+ y 4 n) 2 "> " "" #t))
        (list-ref items i))))

(define (size-of win label value)
  "A size from a menu, or a typed value when the menu offered `custom'."
  (if (equal? value "custom (type a value)")
      (begin
        (clear win)
        (box win (acs-vline) (acs-hline))
        (put win 2 2 (string-append label " in MiB (0 has the usual meaning):"))
        (let ((line (read-line* win 4 2 "> " "" #t)))
          (or (string->number line) 0)))
      value))

(define (layout-rows total efi? esp swap root)
  "The plan as (name start size) rows, plus the MiB used."
  (let* ((first (if efi? esp 1))
         (rows (if efi? (list (list "ESP" 1 esp)) (list (list "biosboot" 1 1))))
         (pos (+ 1 first))
         (rows (if (> swap 0) (append rows (list (list "swap" pos swap))) rows))
         (pos (+ pos (if (> swap 0) swap 0)))
         (root-size (if (> root 0) root (max 0 (- total pos))))
         (rows (append rows (list (list "root" pos root-size)))))
    (list rows (+ pos root-size))))

(define (show-plan win total efi? esp swap root)
  "Draw the layout table and return the MiB that stay unallocated."
  (let* ((plan (layout-rows total efi? esp swap root))
         (rows (car plan))
         (used (cadr plan)))
    (put win 3 2 "Partition     Start (MiB)   Size (MiB)")
    (let loop ((items rows) (row 4))
      (unless (null? items)
        (let ((entry (car items)))
          (put win row 2 (format #f "~a~a~a~a"
                                 (car entry)
                                 (make-string (max 1 (- 14 (string-length (car entry)))) #\space)
                                 (cadr entry)
                                 (make-string (max 1 (- 13 (string-length (number->string (cadr entry))))) #\space)))
          (put win row 28 (format #f "~a" (caddr entry))))
        (loop (cdr items) (+ row 1))))
    (let ((free (- total used)))
      (put win (+ 5 (length rows)) 2
           (format #f "Unallocated: ~a MiB of ~a MiB" free total))
      free)))


(define (gnu-directory-note fields checked)
  "The derived hint under the gnu-directory checkbox.

FIELDS is the form the note sits in; CHECKED is whether the box is ticked.
PRESENT is supplied by the caller binding at page build time: a partition the
installer formats can never already hold gnu/, so the only honest states here
are the two that speak about what will happen -- and when the box is off, the
note says nothing at all rather than promising nothing will happen twice.

The note rides the field model as a note whose options is a procedure: form
recomputes it every redraw, so the text tracks the checkbox instead of the
moment the page was built."
  (let ((present? #f))                     ; a formatted partition starts empty
    (gnu-directory-hint present? (equal? "yes" checked))))

(define (ask-extra-mounts win wizard system-disk)
  "Ask for disks beyond SYSTEM-DISK, one form at a time, until the operator
picks `none'.  Each becomes a mount point on its own disk, with its own erase
consent: one consent never covers two disks.  `/' is not offered here because
it belongs to the system disk, and the validator says so."
  (let ((all (filter (lambda (entry) (not (equal? (disk-name entry) system-disk)))
                     (whole-disks))))
    (let loop ((taken '()))
      (let* ((free (filter (lambda (entry)
                             (not (member (disk-name entry) taken)))
                           all))
             (labels (map (lambda (entry)
                            (format #f "~a  (~a MiB)"
                                    (disk-name entry) (%disk-mib entry)))
                          free))
             (fields (list (make-field "Extra disk" 'menu "none"
                                       (cons "none" labels))
                           (make-field "Write this disk" 'menu "no"
                                       (list "no" "yes"))
                           (make-field "Mount point" 'menu "/gnu"
                                       (list "/home" "/data" "/gnu" "other"))
                           (make-field "Size (MiB, 0 = rest)" 'menu 0
                                       (list 0 1024 8192 32768))
                           (make-field "Filesystem" 'menu "btrfs" (fs-names))
                           (make-field "Put the /gnu directory under this partition"
                                       'check "no" '())
                           ;; The hint is a derived note: it has to say what
                           ;; the checkbox just decided, on a partition whose
                           ;; past the installer only knows by looking inside
                           ;; it (an adopted volume can already carry gnu/).
                           (make-field "" 'note ""
                                       (lambda (fs)
                                         (gnu-directory-note
                                          fs
                                          (field-value
                                           (list-ref fs 5)))))
                           (make-field "Continue" 'action #f '())))
             (r (form win "Additional disk" fields))
             (choice (field-value (list-ref r 0))))
        (if (or (null? free) (equal? choice "none"))
            '()
            (let* ((index (or (list-index (lambda (label)
                                            (equal? label choice))
                                          labels)
                              0))
                   (entry (list-ref free index))
                   (consent? (equal? "yes" (field-value (list-ref r 1))))
                   (mount-point (let ((value (field-value (list-ref r 2))))
                                  (if (equal? value "other")
                                      (ask wizard win 18 "Mount point" "/data")
                                      value)))
                   (size (size-of win "Size" (field-value (list-ref r 3))))
                   (filesystem (field-value (list-ref r 4))))
              (if (not consent?)
                  '()
                  (cons (list (cons 'device (disk-name entry))
                              (cons 'erase #t)
                              (cons 'partitions
                                    (list (list (cons 'mount-point mount-point)
                                                (cons 'size size)
                                                (cons 'filesystem filesystem)
                                                (cons 'gnu-directory
                                                      (equal? "yes"
                                                              (field-value
                                                               (list-ref r 5))))))))
                        (loop (cons (disk-name entry) taken))))))))))

(define (page-storage win wizard)
  (let* ((disks (whole-disks))
         (labels (map (lambda (d)
                        (format #f "~a  (~a MiB)~a"
                                (disk-name d) (%disk-mib d) (%disk-note d)))
                      disks))
         (efi? (eq? (firmware-bootloader) 'grub-efi))
         (fields (list (make-field "Target disk" 'menu
                                   (if (pair? labels) (car labels) "no disk found")
                                   labels)
                       (make-field "Layout" 'menu "standard partitions"
                                   (list "standard partitions" "LVM"))
                       (make-field "Root filesystem" 'menu (fs-default)
                                   (fs-names))
                       (make-field "ESP size (MiB, EFI only)" 'menu 1024
                                   (list 512 1024 2048 "custom (type a value)"))
                       (make-field "Swap size (MiB, 0 = none)" 'menu 0
                                   (list 0 1024 2048 4096 8192 "custom (type a value)"))
                       (make-field "Root size (MiB, 0 = rest of disk)" 'menu 0
                                   (list 0 8192 16384 32768 "custom (type a value)"))
                       (make-field "Encrypt root" 'menu "no" (list "no" "yes (LUKS1)"))
                       (make-field "Partition table" 'menu "gpt"
                                   (list "gpt" "msdos"))
                       (make-field "Root mount options" 'text "" '())
                       (make-field "Continue" 'action #f '())))
         (r (form win "Storage" fields)))
    (let* ((label (field-value (list-ref r 0)))
           (index (or (list-index (lambda (l) (equal? l label)) labels) 0))
           (entry (list-ref disks index))
           (disk (disk-name entry))
           (total (%disk-mib entry))
           (mode (if (equal? "LVM" (field-value (list-ref r 1))) 'lvm 'simple))
           (fs (field-value (list-ref r 2)))
           (esp (size-of win "ESP size" (field-value (list-ref r 3))))
           (swap (size-of win "Swap size" (field-value (list-ref r 4))))
           (root (size-of win "Root size" (field-value (list-ref r 5))))
           (encrypt (equal? "yes (LUKS1)" (field-value (list-ref r 6))))
           (table (if (equal? "msdos" (field-value (list-ref r 7)))
                      'msdos 'gpt))
           (root-options (field-value (list-ref r 8))))
      (clear win)
      (box win (acs-vline) (acs-hline))
      (put win 0 2 " Planned layout ")
      (show-plan win total efi? esp swap root)
      (put win (+ 7 (length (car (layout-rows total efi? esp swap root)))) 2
           (format #f "Filesystem: ~a    Layout: ~a" fs mode))
      (put win (+ 8 (length (car (layout-rows total efi? esp swap root)))) 2
           "Enter accepts    Esc changes the values")
      (refresh win)
      (let ((k (key-code (getch win))))
        (cond ((= k 27) (page-storage win wizard))
              ((= k 3) (quit!))
              (else
               ;; The disks beyond this one are asked for after the plan is
               ;; accepted, so changing a size does not ask about them again.
               (let* ((mounts (ask-extra-mounts win wizard disk))
                      (storage (storage-answers mode disk
                                                #:esp-size esp #:swap-size swap
                                                #:root-size root #:filesystem fs
                                                #:table-type table
                                                #:options root-options
                                                #:mounts mounts)))
                 (if (not encrypt)
                     (wizard-next (wizard-set wizard 'storage storage))
                     (begin
                       (clear win) (box win (acs-vline) (acs-hline))
                       (put win 2 2 "Passphrase for the encrypted root:")
                       (let ((first (read-line* win 4 2 "> " "" #f)))
                         (put win 6 2 "Again:")
                         (let ((again (read-line* win 8 2 "> " "" #f)))
                           (unless (equal? first again)
                             (error "the two passphrases do not match"))
                           (when (> swap 0)
                             (error "an encrypted install cannot keep a separate swap partition; choose 0"))
                           (when (eq? mode 'lvm)
                             (error "encryption is not implemented for LVM storage yet"))
                           (wizard-next
                            (wizard-set wizard 'storage
                                        (storage-answers
                                         mode disk #:esp-size esp #:swap-size swap
                                         #:root-size root #:filesystem fs
                                         #:table-type table
                                         #:options root-options
                                         #:mounts mounts
                                         #:encryption
                                         (list (cons 'mode 'luks)
                                               (cons 'name "cryptroot")
                                               (cons 'passphrase first))))))))))))))))

(define (split-commas text)
  "Split TEXT on commas, dropping the empty pieces and the spaces around
them, so that a list typed on one line becomes a list of servers."
  (let loop ((parts (string-split text #\,)) (acc '()))
    (if (null? parts)
        (reverse acc)
        (let* ((raw (car parts))
               (trimmed (let inner ((chars (string->list raw)) (out '()))
                          (cond ((null? chars) (list->string (reverse out)))
                                ((char-whitespace? (car chars))
                                 (inner (cdr chars) out))
                                (else (inner (cdr chars)
                                             (cons (car chars) out)))))))
          (loop (cdr parts)
                (if (string-null? trimmed) acc (cons trimmed acc)))))))

(define (page-locale win wizard)
  (let* ((fields (list (make-field "Keyboard layout" 'menu "us" %keyboards)
                       (make-field "Timezone" 'menu "UTC" %timezones)
                       (make-field "Locale" 'menu "en_US.utf8" %locales)
                       (make-field "NTP time sync" 'menu "Run as daemon"
                                   (map cdr %ntp-policies))
                       (make-field "NTP servers" 'text "0.pool.ntp.org" '())
                       (make-field "Continue" 'action #f '())))
         (r (form win "Localisation" fields))
         (policy (or (car (find (lambda (entry)
                                  (string=? (cdr entry)
                                            (field-value (list-ref r 3))))
                                %ntp-policies))
                     'daemon))
         (servers (split-commas (field-value (list-ref r 4)))))
    (wizard-next
     (wizard-set
      (wizard-set (wizard-set (wizard-set wizard 'keyboard (field-value (list-ref r 0)))
                              'timezone (field-value (list-ref r 1)))
                  'locale (field-value (list-ref r 2)))
      'ntp (append (list (cons 'policy policy))
                   (if (eq? policy 'daemon)
                       (list (cons 'servers servers))
                       '()))))))

(define (page-source win wizard)
  (let loop ((services (list (list (cons 'url "https://mirror.sjtu.edu.cn/guix")
                                   (cons 'kind 'mirror))
                              (list (cons 'url "https://ci.guix.gnu.org")
                                    (cons 'kind 'official)))) (certificates '()))
    (frame win wizard)
    (put win 2 2 "Substitute servers, tried in this order:")
    (let draw ((items services) (row 4) (n 1))
      (unless (null? items)
        (put win row 4 (format #f "~a) ~a" n (assq-ref (car items) 'url)))
        (draw (cdr items) (+ row 1) (+ n 1))))
    (let* ((row (+ 5 (length services)))
           (action (choose win row "What next?"
                           (list "add a server" "remove a server"
                                 "trust a certificate" "continue")
                           3)))
      (cond
       ((= action 0)
        (frame win wizard)
        (put win 3 2 "Server URL (a mirror, or a guix publish instance):")
        (let ((url (read-line* win 5 2 "> " "https://" #t)))
          ;; A server the operator adds goes first: they added it for a reason,
          ;; and the seeded official server already has everything anyway.
          (loop (cons (list (cons 'url url) (cons 'kind 'mirror))
                      services)
                 certificates)))
       ((= action 1)
        (if (null? services)
            ;; The loop takes the certificates as well as the list: dropping
            ;; them here threw `wrong number of arguments to loop' the moment
            ;; the operator removed the last server and asked to remove
            ;; another, which is the one path that reaches this branch.
            (loop services certificates)
            (let* ((labels (map (lambda (s) (assq-ref s 'url)) services))
                   (i (choose win row "Remove which server?" labels 0)))
              (loop (append (take services i)
                            (drop services (+ i 1)))
                    certificates))))
       ((= action 2)
        ;; Read from the medium the operator is installing from, never over
        ;; the connection the certificate is meant to authenticate.
        (frame win wizard)
        (put win 3 2 "Certificate to trust (a PEM file on this medium):")
        (let ((path (read-line* win 5 2 "> " "" #t)))
          (loop services (cons path certificates))))
       (else
        (frame win wizard)
        (put win 3 2 "HTTP proxy for the installation (empty for none):")
        (let ((proxy (read-line* win 5 2 "> " "" #t)))
          (wizard-next
           (wizard-set
            (wizard-set wizard 'source
                        (append (list (cons 'substitute-services services))
                                (if (null? certificates)
                                    '()
                                    (list (cons 'tls-certificates
                                                (reverse certificates))))))
            'proxy (if (string-null? proxy)
                       #f
                       ;; The readers expect the contract's association list;
                       ;; a bare string made `assq-ref' die mid-install.
                       (list (cons 'http proxy)
                             (cons 'https proxy)))))))))))

(define (page-boot win wizard)
  (let* ((default-index (if (eq? (firmware-bootloader) 'grub-efi) 1 0))
         (fields (list (make-field "Bootloader" 'menu
                                   (if (= default-index 1) "grub-efi" "grub-bios")
                                   (list "grub-bios" "grub-efi"))
                       (boot-timeout-field)
                       (make-field "Kernel arguments" 'menu "quiet"
                                   (list "quiet" "none" "console=ttyS0 quiet"))
                       (make-field "Serial console" 'menu "no" (list "no" "yes (ttyS0)"))
                       (make-field "Continue" 'action #f '())))
         (r (form win "Boot loader" fields))
         (bootloader (string->symbol (field-value (list-ref r 0))))
         (timeout (boot-timeout-value (field-value (list-ref r 1))))
         (args (field-value (list-ref r 2)))
         (serial (equal? "yes (ttyS0)" (field-value (list-ref r 3))))
         (arguments (cond ((equal? args "quiet") (list "quiet"))
                          ((equal? args "none") '())
                          (else (string-tokenize args)))))
    (wizard-next
     (wizard-set
      wizard 'boot
      (append (list (cons 'bootloader bootloader)
                    (cons 'timeout timeout)
                    (cons 'extra-kernel-arguments arguments))
              (if serial
                  (list (cons 'terminal-outputs '(console serial))
                        (cons 'terminal-inputs '(serial)))
                  '()))))))

(define %extra-packages
  '("htop" "vim" "git" "tmux" "curl" "rsync" "btrfs-progs" "xfsprogs"))

(define (%software-entries)
  "The rows of the software page: one label per category followed by its
groups, then the named packages.  Section labels are not selectable."
  (append (concatenate
           (map (lambda (category)
                  (cons (list 'label (car category))
                        (map (lambda (id)
                               (list 'package-group id
                                     (package-group-description id)))
                             (cdr category))))
                (package-group-tree)))
          (list (list 'label "Named packages"))
          (map (lambda (name) (list 'package name #f)) %extra-packages)))

(define (%software-move entries cursor delta)
  "The selectable position DELTA steps from CURSOR, skipping section labels."
  (let ((last (length entries)))
    (let loop ((i (+ cursor delta)))
      (cond ((< i 0) 0)
            ((> i last) last)
            ((and (< i last) (eq? (first (list-ref entries i)) 'label))
             (loop (+ i delta)))
            (else i)))))

(define (%software-save wizard groups packages)
  (let ((software (assq-ref (wizard-answers wizard) 'software)))
    (wizard-next
     (wizard-set wizard 'software
                 (append (list (cons 'package-groups groups)
                               (cons 'extra-packages packages))
                         (let ((manifest (assq-ref software 'manifest)))
                           (if manifest
                               (list (cons 'manifest manifest))
                               '())))))))

(define (page-software win wizard)
  (let* ((software (assq-ref (wizard-answers wizard) 'software))
         (entries (%software-entries)))
    (let loop ((groups (or (assq-ref software 'package-groups) '()))
               (packages (or (assq-ref software 'extra-packages) '()))
               (cursor 0))
      (clear win)
      (box win (acs-vline) (acs-hline))
      (put win 0 2 " Software ")
      (put win 2 2 "Space or Enter marks a group or package; c accepts.")
      ;; Sixteen rows fit between the hint and the footer; the rest scroll
      ;; past, so the cursor decides which slice is on screen.
      (let* ((visible 16)
             (count (length entries))
             (focus (if (>= cursor count) (max 0 (- count 1)) cursor))
             (offset (max 0 (min (- focus (- visible 1))
                                 (max 0 (- count visible))))))
        (let draw ((rows (list-tail entries offset))
                   (row 4)
                   (i offset))
          (when (and (pair? rows) (<= row 19))
            (let ((entry (car rows)))
              (case (first entry)
                ((label)
                 (put win row 2 (format #f " ~a" (second entry))))
                ((package-group)
                 (put win row 2
                      (format #f "~a [~a] ~a  ~a"
                              (if (= i cursor) ">" " ")
                              (if (member (second entry) groups) "x" " ")
                              (second entry) (third entry))))
                ((package)
                 (put win row 2
                      (format #f "~a [~a] ~a"
                              (if (= i cursor) ">" " ")
                              (if (member (second entry) packages) "x" " ")
                              (second entry)))))
              (draw (cdr rows) (+ row 1) (+ i 1))))))
      (put win 21 2
           (format #f "~a Continue"
                   (if (= cursor (length entries)) ">" "")))
      (refresh win)
      (let ((k (key-code (getch win))))
        (cond ((= k KEY_UP)
               (loop groups packages
                     (%software-move entries cursor -1)))
              ((= k KEY_DOWN)
               (loop groups packages
                     (%software-move entries cursor +1)))
              ((= k 27) (request-back!))
              ((= k 3) (quit!))
              ((= k 99)                      ; c: accept
               (%software-save wizard groups packages))
              ((or (= k 10) (= k 13) (= k 32))
               (if (= cursor (length entries))
                   (%software-save wizard groups packages)
                   (let ((entry (list-ref entries cursor)))
                     (case (first entry)
                       ((package-group)
                        (loop (if (member (second entry) groups)
                                  (delete (second entry) groups)
                                  (cons (second entry) groups))
                              packages cursor))
                       ((package)
                        (loop groups
                              (if (member (second entry) packages)
                                  (delete (second entry) packages)
                                  (cons (second entry) packages))
                              cursor))
                       (else (loop groups packages cursor))))))
              (else (loop groups packages cursor)))))))

;; The environments the official Guix installer offers, with what each one
;; arrives as.  Keep in step with gradus/render.scm's environment-service
;; and environment-packages.
(define %environment-labels
  '((gnome "GNOME" "system service")
    (xfce "Xfce" "system service")
    (mate "MATE" "system service")
    (plasma "KDE Plasma" "system service")
    (icewm "Icewm" "package set")
    (openbox "Openbox" "package set")
    (awesome "awesome" "package set")
    (i3 "i3" "package set")
    (ratpoison "ratpoison" "package set")
    (exwm "Emacs EXWM" "package set")
    (sway "Sway" "package set")))

(define (%desktop-save wizard selected)
  "Record the environments and let the profile follow them: none chosen is
headless, anything chosen is a desktop.  Then move on like every other
page's save does."
  (wizard-next
   (let ((wizard (wizard-set wizard 'desktop
                             (list (cons 'environments selected)))))
     (wizard-set wizard 'profile
                 (if (null? selected) "headless" "desktop")))))

(define (page-desktop win wizard)
  "Multi-select the desktop environments, as the official installer offers
them: four arrive as system services, the rest as package sets.  Choosing
none keeps the headless profile."
  (let* ((existing (let ((desktop (assq-ref (wizard-answers wizard) 'desktop)))
                     (and desktop (assq-ref desktop 'environments))))
         (entries %environment-labels))
    (let loop ((selected (or existing '())) (cursor 0))
      (clear win)
      (box win (acs-vline) (acs-hline))
      (put win 0 2 " Desktop environment ")
      (put win 2 2 "Space or Enter marks; c accepts; Esc goes back.")
      (put win 3 2 (if (null? selected)
                       "(none selected = headless)"
                       (format #f "selected: ~a"
                               (string-join (map symbol->string selected)
                                            " "))))
      (let draw ((rows entries) (row 5) (i 0))
        (when (pair? rows)
          (let ((row-info (car rows)))
            (put win row 2
                 (format #f "~a [~a] ~a  ~a"
                         (if (= i cursor) ">" " ")
                         (if (member (first row-info) selected) "x" " ")
                         (second row-info) (third row-info)))
            (draw (cdr rows) (+ row 1) (+ i 1)))))
      (put win 17 2
           (format #f "~a Continue"
                   (if (= cursor (length entries)) ">" "")))
      (refresh win)
      (let ((k (key-code (getch win))))
        (cond ((= k KEY_UP) (loop selected (max 0 (- cursor 1))))
              ((= k KEY_DOWN)
               (loop selected (min (length entries) (+ cursor 1))))
              ((= k 27) (request-back!))
              ((= k 3) (quit!))
              ((= k 99)                       ; c: accept
               (%desktop-save wizard selected))
              ((or (= k 10) (= k 13) (= k 32))
               (if (= cursor (length entries))
                   (%desktop-save wizard selected)
                   (let ((id (first (list-ref entries cursor))))
                     (loop (if (member id selected)
                               (delete id selected)
                               (cons id selected))
                           cursor))))
              (else (loop selected cursor)))))))

(define (%interfaces)
  "The interfaces an operator could install through.

`physical-interfaces' is the same list the web page offers, and the console
must not offer veth or tap devices the live environment made for itself."
  (physical-interfaces))

(define (%yes? value)
  "A checkbox value: the wire says \"yes\"/\"no\", the console may say #t/#f."
  (cond ((boolean? value) value)
        ((string? value) (equal? value "yes"))
        (else (and value #t))))

(define (page-network win wizard)
  "The network page (docs/pages.md, page 7).

  The console asks the same questions the web connection row does, in the
  same order, so an answer file written on one front end is what the other
  would write.  `kind' is not a question: it is what the kernel says about
  the interface, read through `interface-kind' the way the web page reads it.

  The passphrase and the EAP password are `secret' fields: the form masks
  them, and the answer carries them for the live install only unless the
  operator asks to keep them."
  (let* ((fields (list (make-field "Host name" 'text "gradus" '())
                       (make-field "Address" 'menu "Automatic (DHCP)"
                                   (list "Automatic (DHCP)" "Static"))
                       (make-field "Continue" 'action #f '())))
         (r (form win "Network" fields))
         (host (field-value (list-ref r 0)))
         (static? (equal? "Static" (field-value (list-ref r 1)))))
    (page-network-detail win wizard host static?)))

(define (page-network-detail win wizard host static?)
  "Pick the interface, then ask what that interface needs."
  (let* ((ifs (%interfaces))
         (options (if (pair? ifs) ifs (list "eth0")))
         ;; The address fields exist only for static addressing: a DHCP row
         ;; has nothing to type, and a row of empty "Note"s is noise on a
         ;; serial console.
         (r (form win "Connection"
                  (append
                   (list (make-field "Interface" 'menu (car options) options))
                   (if static?
                       (list (make-field "Address/prefix" 'text "192.168.1.10/24" '())
                             (make-field "Gateway" 'text "192.168.1.1" '())
                             (make-field "DNS" 'text "1.1.1.1" '()))
                       '())
                   (list (make-field "Continue" 'action #f '())))))
         (interface (field-value (list-ref r 0)))
         (kind (interface-kind interface)))
    (if (eq? kind 'wireless)
        (page-network-wireless win wizard host static? interface r)
        (wizard-next
         (wizard-set
          (wizard-set wizard 'host-name host)
          'network
          (append
           (list (cons 'management (if static? 'static 'dhcp))
                 (cons 'kind kind)
                 (cons 'interface interface))
           (if static?
               (list (cons 'address (field-value (list-ref r 1)))
                     (cons 'gateway (field-value (list-ref r 2)))
                     (cons 'name-servers (list (field-value (list-ref r 3)))))
               '())))))))

(define (page-network-wireless win wizard host static? interface wired)
  "The wireless questions for INTERFACE, whose address fields came from WIRED."
  (let* ((s (form win "Wireless security"
                  (list (make-field "Security" 'menu "wpa-psk"
                                    '("none" "wpa-psk" "wpa-eap"))
                        (make-field "Continue" 'action #f '()))))
         (security (field-value (list-ref s 0)))
         (w (form win "Wireless"
                  (list (make-field "Wireless SSID" 'text "" '())
                        (if (equal? security "wpa-psk")
                            (make-field "Passphrase" 'secret "" '())
                            (make-field "Passphrase" 'note
                                        "used by the EAP form below" '()))
                        (make-field "Keep credentials after installation?"
                                    'check "no" '())
                        (make-field "Continue" 'action #f '()))))
         (ssid (field-value (list-ref w 0)))
         (passphrase (field-value (list-ref w 1)))
         (remember (%yes? (field-value (list-ref w 2))))
         (base (append
                (list (cons 'management (if static? 'static 'dhcp))
                      (cons 'kind 'wireless)
                      (cons 'interface interface))
                (if static?
                    (list (cons 'address (field-value (list-ref wired 1)))
                          (cons 'gateway (field-value (list-ref wired 2)))
                          (cons 'name-servers
                                (list (field-value (list-ref wired 3)))))
                    '())
                (if (equal? security "none")
                    (list (cons 'security 'none) (cons 'ssid ssid))
                    (append
                     (list (cons 'security (string->symbol security))
                           (cons 'ssid ssid))
                     (if (and (equal? security "wpa-psk")
                              (string? passphrase)
                              (not (string-null? passphrase)))
                         (list (cons 'passphrase passphrase))
                         '())))
                (if remember (list (cons 'persist-credentials #t)) '()))))
    (if (equal? security "wpa-eap")
        (let* ((e (form win "802.1X"
                        (list (make-field "EAP method" 'menu "PEAP"
                                          '("PEAP" "TTLS" "TLS" "PWD"))
                              (make-field "Inner method" 'menu "MSCHAPv2"
                                          '("MSCHAPv2" "GTC" "PAP"))
                              (make-field "Identity" 'text "" '())
                              (make-field "Anonymous identity" 'text "" '())
                              (make-field "Password" 'secret "" '())
                              (make-field "Client certificate" 'text "" '())
                              (make-field "CA certificate" 'text "" '())
                              (make-field "Continue" 'action #f '()))))
               (method (string->symbol (field-value (list-ref e 0))))
               (inner (string->symbol (field-value (list-ref e 1))))
               (identity (field-value (list-ref e 2)))
               (anonymous (field-value (list-ref e 3)))
               (password (field-value (list-ref e 4)))
               (client-cert (field-value (list-ref e 5)))
               (ca (field-value (list-ref e 6)))
               (eap (append
                     (list (cons 'eap-method method)
                           (cons 'eap-inner inner)
                           (cons 'identity identity))
                     (if (string-null? anonymous) '()
                         (list (cons 'anonymous-identity anonymous)))
                     (if (string-null? password) '()
                         (list (cons 'password password)))
                     (if (string-null? client-cert) '()
                         (list (cons 'client-certificate client-cert)))
                     ;; An empty CA means the server is not verified; the
                     ;; page said so and the value travels.
                     (list (cons 'ca-certificate
                                 (if (string-null? ca) #f ca))))))
          (wizard-next
           (wizard-set (wizard-set wizard 'host-name host)
                       'network (append base (list (cons 'eap eap))))))
        (wizard-next
         (wizard-set (wizard-set wizard 'host-name host) 'network base)))))

(define (page-users win wizard)
  (let* ((name (ask wizard win 3 (tr wizard 'username) "user"))
         (password (ask-password wizard win 5 (tr wizard 'password)))
         (again (ask-password wizard win 7 (tr wizard 'password-again)))
         (root (ask-password wizard win 9 (tr wizard 'root-password)))
         (root-again (ask-password wizard win 11 (tr wizard 'password-again)))
         (_ (unless (equal? password again)
              (error "the two passwords do not match")))
         (_ (unless (equal? root root-again)
              (error "the two root passwords do not match")))
         ;; Root's access over SSH is a decision of its own: disabled is the
         ;; default, and `key only' needs a key, or the machine is reachable
         ;; by nothing at all.
         (policy-index (choose win 13 "Root login over SSH"
                               (list "disabled" "key only" "password") 0))
         (policy (list-ref '(disabled key-only password) policy-index))
         (root-keys (if (eq? policy 'key-only)
                        (list (ask wizard win 20 "Root SSH public key"
                                   "ssh-ed25519 AAAA..."))
                        '()))
         (s (salt))
         (w (wizard-set wizard 'users
                        (list (list (cons 'name name)
                                    (cons 'group "users")
                                    (cons 'password (crypt password s)))))))
    (wizard-next
     (wizard-set
      (wizard-set (wizard-set w 'root-password (crypt root s))
                  'root-ssh policy)
      'root-ssh-keys root-keys))))

(define (wizard-goto wizard step)
  "Jump to STEP, keeping the answers collected so far."
  (list (car wizard) step (caddr wizard)))

;; The review workflow's state lives in core (gradus review); this front end
;; holds the current state, renders it and sends events back — a web front
;; end will drive the same record.
(define %review-root "/mnt/target")
(define %review-answers-file "/tmp/gradus-answers.scm")
(define %review-state #f)

(define %review-labels
  '((host-name . "host name") (disk . "disk") (layout . "layout")
    (bootloader . "bootloader") (network . "network")
    (substitute-urls . "substitutes")
    (packages . "packages") (accounts . "accounts")
    (desktop . "desktop") (system . "system")))

(define (call-without-screen win thunk)
  "Run THUNK with the terminal outside ncurses — the editor and the install
log own the console — then bring the screen back by redrawing WIN."
  (endwin)
  (let ((result (thunk)))
    (clear win)
    (refresh win)
    result))

(define (%format-review-value key value)
  (cond ((not (list? value)) value)
        ((null? value) (if (eq? key 'substitute-urls) "official" "(none)"))
        ((eq? key 'packages)
         (if (<= (length value) 8)
             (string-join value " ")
             (format #f "~a (~a ... +~a)" (length value)
                     (string-join (take value 8) " ")
                     (- (length value) 8))))
        (else (string-join value " "))))

(define (%review-rows state answers)
  (map (lambda (pair)
         (cons (assq-ref %review-labels (car pair))
               (%format-review-value (car pair) (cdr pair))))
       (review-summary state answers)))

(define (%confirm-erase win answers)
  "Ask for the consent the prepare step is about to act on.  The default is
'no': consent is a deliberate keypress, never the resting position."
  (let* ((storage (assq-ref answers 'storage))
         (disk (assq-ref storage 'disk)))
    (clear win)
    (box win (acs-vline) (acs-hline))
    (put win 0 2 " Erase ")
    (put win 2 2 (format #f "Preparing the target writes to ~a." disk))
    (put win 3 2 "Every partition and every file on it will be lost.")
    (let ((index (choose win 5 "Continue?"
                         (list "no, back to review"
                               (format #f "yes, erase ~a" disk))
                         0)))
      (= index 1))))

(define (%begin-prepare win wizard answers)
  "Gate one: consent, then prepare and render.  Returns the wizard to stay
on, or 'quit' when validation mode has printed its plan."
  (if (not (%confirm-erase win answers))
      wizard
      (if (%dry-run?)
          (begin
            (endwin)
            (validate-answers answers)
            (display (plan->string
                      (configuration-plan (render-answers answers))))
            (format #t "~%dry run: nothing was written~%")
            'quit)
          (begin
            (call-with-output-file %review-answers-file
              (lambda (port)
                (format port ";; written by the gradus installer~%~s~%"
                        answers)))
            (let ((outcome
                   (call-without-screen
                    win
                    (lambda ()
                      (catch #t
                        (lambda ()
                          (set! %review-state
                                (review-prepare answers %review-answers-file
                                                %review-root))
                          #t)
                        (lambda (key . args)
                          (list 'error (format #f "~a" args))))))))
              (if (eq? outcome #t)
                  wizard
                  (begin
                    (clear win)
                    (box win (acs-vline) (acs-hline))
                    (put win 0 2 " Prepare failed ")
                    (put win 2 2 (format #f "~a"
                                         (if (pair? outcome)
                                             (cadr outcome)
                                             outcome)))
                    (put win 4 2 "Press any key to return to the review.")
                    (refresh win)
                    (key-code (getch win))
                    wizard)))))))

(define (page-declaration-view win wizard)
  "Scrollable text of the declaration: what is on disk, not a summary of it."
  (let ((text (review-declaration-text %review-state)))
    (if (not text)
        (begin
          (clear win)
          (box win (acs-vline) (acs-hline))
          (put win 0 2 " Declaration ")
          (put win 2 2 "No declaration has been prepared.")
          (put win 4 2 "Press any key to return to the review.")
          (refresh win)
          (key-code (getch win))
          wizard)
        (let ((lines (string-split text #\newline)))
          (let loop ((offset 0))
            (let ((at (min offset (max 0 (- (length lines) 1)))))
              (clear win)
              (box win (acs-vline) (acs-hline))
              (put win 0 2 " Declaration ")
              (let draw ((rest (list-tail lines at)) (row 2))
                (when (and (pair? rest) (<= row 20))
                  (put win row 2 (car rest))
                  (draw (cdr rest) (+ row 1))))
              (put win 22 2 "Up/Down, PgUp/PgDn scroll; Esc back.")
              (refresh win)
              (let ((k (key-code (getch win))))
                (cond ((= k KEY_UP) (loop (max 0 (- at 1))))
                      ((= k KEY_DOWN) (loop (+ at 1)))
                      ((or (= k KEY_PPAGE) (= k 107)) (loop (max 0 (- at 10))))
                      ((or (= k KEY_NPAGE) (= k 106)) (loop (+ at 10)))
                      ((or (= k 27) (= k 113)) wizard) ; Esc or q
                      ((= k 3) (quit!))
                      (else (loop at))))))))))

(define (%edit-declaration win)
  "Hand the declaration to nano; on the way back the review re-reads the
file, so whatever changed — or broke — is what the next draw shows."
  (let ((path (review-declaration %review-state)))
    (when (and path (file-exists? path))
      (if (not (zero? (status:exit-val
                       (system* "sh" "-c"
                                "command -v nano >/dev/null 2>&1"))))
          (begin
            (clear win)
            (box win (acs-vline) (acs-hline))
            (put win 0 2 " Editor ")
            (put win 2 2 "nano is not available on this system.")
            (put win 4 2 "Press any key to return to the review.")
            (refresh win)
            (key-code (getch win)))
          (call-without-screen win (lambda () (system* "nano" path)))))))


(define (%ask-file win wizard)
  "Ask for one file to place in the target and return the wizard with it
recorded.  The source may be a path on the medium or the content itself; the
validator and the installer decide which, in that order."
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 " Additional file ")
  (put win 3 2 "Source (a path on this medium, or the content):")
  (let ((source (read-line* win 5 2 "> " "" #t)))
    (put win 7 2 "Destination (absolute path on the target):")
    (let ((destination (read-line* win 9 2 "> " "/etc/" #t)))
      (put win 11 2 "Mode (three or four octal digits):")
      (let ((mode (read-line* win 13 2 "> " "0644" #t)))
        (let ((answers (wizard-answers wizard)))
          (wizard-set
           wizard 'files
           (append (or (assq-ref answers 'files) '())
                   (list (list (cons 'source source)
                               (cons 'destination destination)
                               (cons 'mode mode))))))))))

(define (%ask-scripts win wizard)
  "Ask for the two scripts the contract offers and return the wizard with
whichever were named.  An empty line means none: a script nobody wrote is not
a script that failed."
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 " Scripts ")
  (put win 3 2 "Pre-install script (runs before anything is written; empty for none):")
  (let ((pre (read-line* win 5 2 "> " "" #t)))
    (put win 7 2 "Post-install script (runs inside the target; empty for none):")
    (let ((post (read-line* win 9 2 "> " "" #t)))
      (let ((answers (wizard-answers wizard))
            (named (filter (lambda (pair) (non-empty-string? (cdr pair)))
                           (list (cons 'pre-install pre)
                                 (cons 'post-install post)))))
        (if (null? named)
            wizard
            (wizard-set wizard 'scripts
                        (append (or (assq-ref answers 'scripts) '())
                                named)))))))

(define (%show-message win title text)
  "A box the operator dismisses with a key: what an action reports when it
cannot report it through a form."
  (clear win)
  (box win (acs-vline) (acs-hline))
  (put win 0 2 title)
  (put win 2 2 (format #f "~a" text))
  (put win 4 2 "Press any key to return to the review.")
  (refresh win)
  (key-code (getch win)))

(define (%save-configuration win wizard)
  "Ask for a directory and write the declaration and the answers there.
docs/contract.md §5: saving is how a reviewed configuration leaves the
installer and reaches a repository, so a front end has to offer it."
  (let* ((state %review-state))
    (if (not (and state (review-prepared? state)))
        (%show-message win " Save the configuration "
                       "Nothing has been prepared yet.")
        (let* ((f (form win "Save the configuration"
                        (list (make-field "Directory" 'text "/mnt" '())
                              (make-field "Continue" 'action #f '()))))
               (directory (field-value (list-ref f 0))))
          (catch #t
            (lambda ()
              (let ((written (review-save state directory)))
                (%show-message win " Saved "
                               (format #f "~a and ~a" (car written) (cadr written)))))
            (lambda (key . args)
              (%show-message win " Cannot save "
                             (format #f "~a" args))))))
    wizard))

(define (page-review win wizard)
  ;; A summary a human can check, with a way back into each page that feeds
  ;; it.  Before the target is prepared the summary comes from the answers;
  ;; after it, the declaration file is the truth, so a hand edit is what the
  ;; page shows and a settings change re-renders the file on the way back.
  (let* ((answers (with-defaults (wizard-answers wizard)))
         (state (review-sync
                 (or %review-state
                     (review-initial %review-root %review-answers-file))
                 answers))
         (_ (set! %review-state state))
         (prepared? (review-prepared? state))
         (problem (and prepared? (review-check state)))
         (edited? (and prepared? (review-hand-edited? state)))
         (rows (%review-rows state answers))
         (menu (review-menu prepared?))
         ;; The summary and the menu share this box, and the menu is anchored
         ;; to its last interior line.  Laid out the other way round -- rows
         ;; from a fixed line 3, menu wherever its own formula put it -- the
         ;; ninth row landed on the menu's label and the two were written over
         ;; each other: `system: UTC, en_US.utf8, ...` came out as
         ;; `What next?C, en_US.utf8, ...`, with the row's own label gone.
         ;; So the menu's position is computed first and the rows are placed
         ;; above it.  The help text rides on the label line here, which is
         ;; what buys back the row: with it on its own line the prepared menu
         ;; and a full summary cannot both fit a 24-line terminal.
         (layout (review-layout (getmaxy win) (length rows) (length menu)))
         (row-start (max 1 (car layout)))
         (menu-y (cdr layout)))
    (clear win)
    (box win (acs-vline) (acs-hline))
    (put win 0 2
         (format #f " Review ~a"
                 (cond (problem "— declaration has errors")
                       (edited? "— edited by hand")
                       (else ""))))
    (let draw ((items rows) (row row-start))
      (unless (null? items)
        (put win row 2 (format #f "~a: ~a" (car (car items)) (cdr (car items))))
        (draw (cdr items) (+ row 1))))
    (let* ((choice (choose win menu-y "What next?" menu 0 #f))
           (jumps (review-jumps))
           (jump-offset (review-jump-offset menu)))
      ;; Which entry this is comes from `review-action', so that the indices
      ;; are one tested place rather than five conditions that must agree
      ;; with the menu's own order.
      (case (review-action prepared? choice menu)
        ((add-file) (%ask-file win wizard))
        ((add-script) (%ask-scripts win wizard))
        ((prepare) (%begin-prepare win wizard answers))
        ((install) (wizard-next wizard))
        ((declaration)
         ;; The same file either way; read is the default because reading is
         ;; what a review is for.
         (if (= (choose win 6 "Declaration"
                        (list "read it" "edit it") 0)
                1)
             (%edit-declaration win)
             (page-declaration-view win wizard))
         wizard)
        ((save) (%save-configuration win wizard))
        (else
         (wizard-goto wizard (list-ref jumps (- choice jump-offset))))))))

;; Set by run-tui: when true, the final wizard step checks and prints the
;; plan without writing anything (contract §2, validation mode).
(define %dry-run? (make-parameter #f))

(define (page-install win wizard)
  "The commit: an explicit second confirmation, then the prepared
declaration is installed.  From here the console belongs to the install log."
  (let* ((answers (with-defaults (wizard-answers wizard)))
         (storage (assq-ref answers 'storage))
         (disk (assq-ref storage 'disk))
         (state %review-state)
         (problem (and (review-prepared? state) (review-check state)))
         (edited? (and (review-prepared? state) (review-hand-edited? state))))
    (clear win)
    (box win (acs-vline) (acs-hline))
    (put win 0 2 " Install ")
    (put win 2 2 (format #f "The declaration for ~a is ready." disk))
    (when edited?
      (put win 3 2 "It carries your hand edits."))
    (let ((index (choose win 5 "Install the system now?"
                         (list "no, back to review"
                               (format #f "yes, install to ~a" disk))
                         0)))
      (if (= index 0)
          (wizard-back wizard)
          (if problem
              (begin
                (clear win)
                (box win (acs-vline) (acs-hline))
                (put win 0 2 " Declaration problem ")
                (put win 2 2 (format #f "~a" problem))
                (put win 4 2 "Fix it with edit declaration; returning to")
                (put win 5 2 "the review.")
                (put win 7 2 "Press any key.")
                (refresh win)
                (key-code (getch win))
                (wizard-back wizard))
              (begin
                (endwin)
                (catch #t
                  (lambda () (review-install state))
                  (lambda (key . args)
                    (format (current-error-port) "install failed: ~a ~s~%"
                            key args)
                    (exit 1)))
                (format #t "~a~%  ~a/etc/config.scm~%"
                        (tr wizard 'done) %review-root)
                'quit))))))

(define %pages
  `((language . ,page-language)
    (locale . ,page-locale)
    (source . ,page-source)
    (desktop . ,page-desktop)
    (storage . ,page-storage)
    (boot . ,page-boot)
    (software . ,page-software)
    (network . ,page-network)
    (users . ,page-users)
    (review . ,page-review)
    (install . ,page-install)))

;; ------------------------------------------------------------------ main

(define (run-tui dry-run?)
  "Run the interactive installer in this terminal.  When DRY-RUN? is true the
wizard runs normally and the final step checks and prints the plan without
writing anything, per contract §2 (validation mode)."
  (parameterize ((%dry-run? dry-run?))
   (let ((win (initscr)))
    ;; raw mode, not cbreak: cbreak leaves ISIG on, so ^C would signal the
    ;; process instead of reaching us as a key, and the installer has to shut
    ;; the terminal down cleanly itself.
    (raw!)
    ;; Without keypad mode the arrows arrive as the raw ESC [ A sequences,
    ;; and the leading ESC looks exactly like the "go back" key.
    (keypad! win #t)
    (let loop ((wizard (make-wizard)))
      (cond
       ;; Validation mode is over: page-review printed the plan and says so
       ;; by returning the symbol `quit'.  It is not a wizard, so it has to be
       ;; matched before anything reads it as one -- `wizard-complete?' calls
       ;; `cadr' on it, which threw `wrong-type-arg' and made a successful run
       ;; report a page error on its way out.
       ((eq? wizard 'quit) 0)
       ((wizard-complete? wizard)
        ((cdr (assoc 'install %pages)) win wizard))
       (else
        (frame win wizard)
        (let ((page (cdr (assoc (wizard-step wizard) %pages))))
          (catch #t
            (lambda ()
              (loop (page win wizard)))
            (lambda (key . args)
              (cond
               ((eq? key 'gradus-back) (loop (wizard-back wizard)))
               ((eq? key 'gradus-quit)
                (endwin)
                (format (current-error-port) "Aborted; nothing was changed.~%")
                130)
               (else
                (endwin)
                (format (current-error-port) "page error at ~a: ~a ~s~%"
                        (wizard-step wizard) key args)
                1))))))))
     0)))
