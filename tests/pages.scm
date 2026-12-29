;;; tests/pages.scm — the page model every front end shares.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-1)
             (srfi srfi-13)
             (srfi srfi-35)
             (srfi srfi-64)
             (ice-9 format)
             (gradus answers)
             (gradus pages)
             (gradus wizard))

(define runner (test-runner-simple))
(test-runner-current runner)

(define w (make-wizard))

;;; The field model is data, so a front end can render it without a terminal.

(test-equal "a field carries label, kind, value and options"
  '("Host name" text "gradus")
  (let ((f (make-field "Host name" 'text "gradus" '())))
    (list (field-label f) (field-kind f) (field-value f))))

(test-equal "field-with-value keeps everything but the value"
  "Timezone"
  (field-label
   (field-with-value (make-field "Timezone" 'menu "UTC" '("UTC")) "Europe/Berlin")))

;;; Every step has a title, and every step that collects has fields.

(for-each
 (lambda (step)
   (test-assert (string? (page-title step))
     (format #f "every step has a title: ~a" step)))
 %wizard-steps)

;; The install page collects no fields.  The settings screen does carry
;; controls — its summaries and its two actions — but it collects no setting:
;; `page-actions?` still says its values are not a form.
(test-equal "the install page collects no fields"
  '(install)
  (filter (lambda (step)
            (and (page-actions? step)
                 (null? (page-fields step w))))
          %wizard-steps))

(test-assert "the settings screen is an action page too"
  (page-actions? 'review))

;; Its controls are summaries and actions, never a field that collects a value.
(let ((kinds (map field-kind (page-fields 'review w))))
  (test-assert "the settings screen carries only summaries and actions"
    (every (lambda (kind) (memq kind '(summary action))) kinds))
  (test-assert "and at least one summary, so it is a proposal"
    (memq 'summary kinds)))

(test-assert "locale collects five fields"
  (= 5 (length (page-fields 'locale w))))

(test-assert "storage collects at least the system disk's fields"
  (>= (length (page-fields 'storage w)) 9))

(test-assert "users collects the repeats that keep a typo honest"
  (= 7 (length (page-fields 'users w))))

;;; Option lists are whole: trimming them is a front end's decision.

(test-assert "the keyboard list is not a sample" (>= (length %keyboards) 25))
(test-assert "the timezone list spans continents" (>= (length %timezones) 40))
(test-assert "the locale list is not a sample" (>= (length %locales) 20))
(test-equal "three time policies, with their labels"
  3 (length %ntp-policies))

;;; The hardware probes read the machine, not a screen.

(test-assert "whole-disks returns a list" (list? (whole-disks)))
;; A floppy reports a size near zero and sorts early in /sys/block, so it
;; would be chosen as the target — where disk-busy? rightly refuses it as
;; removable media.  It belongs with the optical drive: not an install target.
(test-assert "whole-disks lists no floppy"
  (not (any (lambda (entry) (string-prefix? "fd" entry)) (whole-disks))))
;; The label goes to the front end and comes back for an index match, so its
;; shape is part of the wire: a size must never print as scientific notation.
(test-equal "a tiny size prints as a decimal, not 3.8e-6"
  "0.0" (disk-size-label 0.000003814697265625))
(test-equal "a large size keeps one decimal"
  "465.8" (disk-size-label 465.76416015625))
(test-assert "mounted-pairs returns a list" (list? (mounted-pairs)))
(test-assert "ram-mib is a positive integer"
  (and (integer? (ram-mib)) (positive? (ram-mib))))

;;; Answer-writing: the answer shape is decided here, not by a front end.

(test-equal "language moves on to the next step"
  'locale (wizard-step (page-apply 'language w (list "English"))))

(test-equal "the interface language index follows the label"
  1 (wizard-language (page-apply 'language w (list "English"))))

(let* ((w1 (page-apply 'locale w (map field-value (page-fields 'locale w))))
       (answers (wizard-answers w1)))
  (test-equal "locale writes the keyboard" "us"
    (assq-ref answers 'keyboard))
  (test-equal "locale writes the timezone" "UTC"
    (assq-ref answers 'timezone))
  (test-equal "ntp carries its policy and its servers, in table order"
    '((policy . daemon) (servers "0.pool.ntp.org" "1.pool.ntp.org"))
    (assq-ref answers 'ntp)))

(let* ((fields (page-fields 'locale w))
       (without (map (lambda (f)
                       (if (string=? (field-label f) "NTP time sync")
                           f
                           f))
                     fields))
       (w1 (page-apply 'locale w (append (take (map field-value without) 3)
                                          (list "Off" '(("0.pool.ntp.org")))))))
  (test-equal "a policy of off installs no server list"
    '((policy . off))
    (assq-ref (wizard-answers w1) 'ntp)))

(let* ((checks (page-fields 'desktop w))
       (w1 (page-apply 'desktop w
                       (map (lambda (f)
                              (and (eq? (field-kind f) 'check)
                                   (string=? (field-label f) "GNOME")))
                            checks))))
  ;; contract.md: (desktop (environments . (gnome))) — the same shape the
  ;; console writes.
  (test-equal "one ticked environment becomes a Guix name"
    '(gnome) (assq-ref (assq-ref (wizard-answers w1) 'desktop) 'environments))
  (test-equal "tickling anything turns the profile into desktop"
    "desktop" (assq-ref (wizard-answers w1) 'profile)))

(test-equal "nothing tickled keeps the profile headless"
  "headless"
  (assq-ref (wizard-answers
             (page-apply 'desktop w
                         (map (lambda (f) #f) (page-fields 'desktop w))))
            'profile))

;;; Passwords leave this process only as crypt(3) strings, and the repeat is
;;; compared here so that no front end can forget.

(let* ((w1 (page-apply 'users w
                       (list "alice" "s3cret" "s3cret" "r00t" "r00t"
                            "disabled" "")))
       (answers (wizard-answers w1)))
  (test-assert "the user password is hashed"
    (string-prefix? "$6$" (assq-ref (car (assq-ref answers 'users)) 'password)))
  (test-assert "the root password is hashed"
    (string-prefix? "$6$" (assq-ref answers 'root-password)))
  (test-equal "root ssh defaults to disabled" 'disabled
    (assq-ref answers 'root-ssh)))

(test-error "mismatched repeats are refused" #t
            (page-apply 'users w (list "alice" "a" "b" "r" "r" "disabled" "")))

;;; The boot page writes the whole bootloader answer, not only its name.
(test-assert "the timeout menu offers an indefinite wait"
  (member "Wait indefinitely" (field-options (list-ref (page-fields 'boot w) 3))))
(test-equal "the web choice becomes an integer timeout" -1
  (let ((result (page-apply 'boot w '("grub-efi" "linux-libre" ""
                                      "Wait indefinitely" "no" "yes"))))
    (assq-ref (assq-ref (wizard-answers result) 'boot) 'timeout)))

(let* ((w1 (page-apply 'boot w (map field-value (page-fields 'boot w))))
       (boot (assq-ref (wizard-answers w1) 'boot)))
  (test-equal "boot holds the bootloader this firmware can boot"
    (firmware-bootloader)
    (assq-ref boot 'bootloader))
  (test-equal "boot holds a timeout" 5 (assq-ref boot 'timeout))
  (test-equal "the kernel package lives inside the boot answer" 'linux-libre
    (assq-ref boot 'kernel))
  (test-assert "the boot page does not offer generation retention"
    (not (member "Keep N generations" (map field-label (page-fields 'boot w)))))
  (test-assert "the boot answer omits generation retention"
    (not (assq 'keep-generations boot)))
  (test-assert "nothing boot-related leaks to a top-level key"
    (not (assq 'kernel (wizard-answers w1)))))


;;; The source page carries four sections between its four tables, so a value
;;; list for it is: section, substitutes, section, channels, section,
;;; certificates, section, proxy, no_proxy.  The helper keeps the tests about
;;; the answers rather than about the empty slots.
(define (source-values substitutes channels certificates proxy no-proxy)
  (list "" substitutes "" channels "" certificates "" proxy no-proxy))

;;; The kind is what the operator chose in the row, not something guessed from
;;; the URL.

(let* ((w1 (page-apply 'source w
                       (source-values
                        '(("sjtu" "https://mirror.sjtu.edu.cn/guix" "mirror" "")
                          ("ci" "https://ci.guix.gnu.org" "official" ""))
                        '() '() "http://proxy.example:3128" "")))
       (source (assq-ref (wizard-answers w1) 'source))
       (services (assq-ref source 'substitute-services)))
  (test-equal "two services, in the order given" 2 (length services))
  (test-equal "the first service keeps the mirror's kind" 'mirror
    (assq-ref (car services) 'kind))
  (test-equal "the second row's kind is what the row said" 'official
    (assq-ref (cadr services) 'kind))
  (test-equal "and the URL travels with it"
    "https://mirror.sjtu.edu.cn/guix" (assq-ref (car services) 'url))
  (test-equal "a proxy is recorded as an association list, as answers.scm needs"
    "http://proxy.example:3128"
    (assq-ref (assq-ref (wizard-answers w1) 'proxy) 'http)))

;; no_proxy is a list of hosts, not a string: answers.scm refuses a string.
(let* ((w1 (page-apply 'source w
                       (source-values '() '() '()
                                      "http://p.example:3128"
                                      "localhost, 10.0.0.1")))
       (proxy (assq-ref (wizard-answers w1) 'proxy)))
  (test-equal "no_proxy splits into host names"
    '("localhost" "10.0.0.1") (assq-ref proxy 'no-proxy))
  (test-equal "and http carries the proxy" "http://p.example:3128"
    (assq-ref proxy 'http))
  (test-assert "nothing proxy-shaped is left as a bare string"
    (list? proxy)))

;; A builder row carries its key; a row with no key carries no key field.
(let* ((w1 (page-apply 'source w
                       (source-values
                        '(("b" "https://builder.example" "builder" "KEY1")
                          ("m" "https://mirror.example" "mirror" ""))
                        '() '() "" "")))
       (services (assq-ref (assq-ref (wizard-answers w1) 'source)
                           'substitute-services)))
  (test-equal "a builder row keeps its key" "KEY1"
    (assq-ref (car services) 'key))
  (test-equal "a mirror row has no key at all" #f
    (assq-ref (cadr services) 'key)))

;; Certificates and channels are tables too.
(let* ((w1 (page-apply 'source w
                       (source-values
                        '() '(("channels.scm" "abc123" ""))
                        '(("corp-ca" "file" "CN=Corp CA")) "" "")))
       (source (assq-ref (wizard-answers w1) 'source)))
  (test-equal "a channel row keeps its pin" "abc123"
    (assq-ref (car (assq-ref source 'channels)) 'pin))
  (test-equal "a certificate row keeps its source" 'file
    (assq-ref (car (assq-ref source 'tls-certificates)) 'source)))

(test-equal "an empty proxy is no proxy"
  #f (assq-ref (wizard-answers
                (page-apply 'source w (source-values '() '() '() "" "")))
               'proxy))

;;; Network: the table collects, the answer converges on contract.md's single
;;; (network …) — one interface, one method (docs/pages.md, page 7).

(define* (network-row interface method
                      #:key (role "management") (security "none") (ssid "")
                      (passphrase "") (remember #f) (kind "ethernet")
                      (address "") (gateway "") (dns "")
                      (eap-method "PEAP") (eap-inner "MSCHAPv2")
                      (identity "") (anonymous "") (password "")
                      (client-cert "") (ca ""))
  "A connections-table row, in the layout the page produces: the summary
cells the table shows (interface, kind, method, role) followed by the detail
cells the row's own page collects (security, SSID, passphrase, remember,
address, gateway, DNS, then the row's 802.1X settings)."
  (list interface kind method role
        security ssid passphrase remember address gateway dns
        eap-method eap-inner identity anonymous password client-cert ca))

(define (apply-network rows)
  (page-apply 'network w (list "nas" rows)))

(let* ((w1 (apply-network
            (list (network-row "eno1" "static" #:address "10.0.0.2/24"
                               #:gateway "10.0.0.1"
                               #:dns "10.0.0.53 1.1.1.1"))))
       (network (assq-ref (wizard-answers w1) 'network)))
  (test-equal "the host name" "nas" (assq-ref (wizard-answers w1) 'host-name))
  (test-equal "static mode" 'static (assq-ref network 'management))
  (test-equal "the marked row's interface" "eno1" (assq-ref network 'interface))
  (test-equal "two name servers, split from the cell"
    '("10.0.0.53" "1.1.1.1") (assq-ref network 'name-servers)))

;; Only the row marked as the management connection becomes the answer, and a
;; row that is not marked is not silently promoted.
(let* ((w1 (apply-network
            (list (network-row "eno1" "static" #:address "10.0.0.9/24"
                               #:gateway "10.0.0.1" #:role "member")
                  (network-row "wlp1" "dhcp" #:role "management"))))
       (network (assq-ref (wizard-answers w1) 'network)))
  (test-equal "the marked row wins, not the first one" "wlp1"
    (assq-ref network 'interface))
  (test-equal "and dhcp carries no address" #f (assq-ref network 'address)))

;; A DHCP row's DNS cell holds what the live environment's lease gave, which
;; is this machine's resolver and not the target's: dhcpcd in the target takes
;; its own.  Writing it into the answer produced a file the validator refuses.
(let* ((w1 (apply-network
            (list (network-row "eno1" "dhcp" #:dns "10.0.0.53 1.1.1.1"))))
       (network (assq-ref (wizard-answers w1) 'network)))
  (test-equal "a dhcp row carries no name-servers"
    #f (assq-ref network 'name-servers)))

;; 802.1X: security and the eap section travel with the answer.
(let* ((w1 (apply-network
            (list (network-row "wlp1" "dhcp" #:security "wpa-eap"
                               #:ssid "CorpWifi"
                               #:identity "alice"
                               #:anonymous "anonymous@corp"
                               #:password "s3cret"))))
       (network (assq-ref (wizard-answers w1) 'network))
       (eap (assq-ref network 'eap)))
  (test-equal "the security method travels" 'wpa-eap (assq-ref network 'security))
  (test-equal "the SSID travels" "CorpWifi" (assq-ref network 'ssid))
  (test-equal "the eap identity travels" "alice" (assq-ref eap 'identity))
  (test-equal "an empty CA is the value #f, not an omission" #f
    (assq-ref eap 'ca-certificate)))

;; With no interface marked, the page does not advance: the wizard comes back
;; with the same step, which is how "mark a row before continuing" is said
;; without an exception (docs/pages.md, page 7).
(let* ((at-network (let loop ((x w) (n 0))
                     (if (or (eq? (wizard-step x) 'network) (> n 12))
                         x
                         (loop (wizard-next x) (+ n 1)))))
       (w1 (page-apply 'network at-network
                       (list "nas" (list (network-row "eno1" "dhcp"
                                                      #:role "member"))
                             "PEAP" "MSCHAPv2" "" "" "" "" ""))))
  (test-equal "an unmarked table stays on the network page" 'network
    (wizard-step w1)))
;; answers.scm refuses an address or gateway next to dhcp — "set
;; (management . static) or drop them" — so the wizard must not write them
;; in the default mode.  Rendering reads them only when management is
;; static, so dropping them changes nothing else.
(let ((network (assq-ref (wizard-answers
                          (page-apply 'network w
                                      (map field-value
                                           (page-fields 'network w))))
                         'network)))
  (test-assert "dhcp carries no address and no gateway"
    (and (not (assq-ref network 'address))
         (not (assq-ref network 'gateway)))))

;;; Storage: the label a front end shows is matched back to a device, so a
;;; re-ordered list cannot silently pick another disk.

(let* ((w1 (page-apply 'storage w (map field-value (page-fields 'storage w))))
       (storage (assq-ref (wizard-answers w1) 'storage)))
  (test-assert "storage answers exist" (pair? storage))
  (test-equal "the table type is written" 'gpt
    (assq-ref storage 'table-type)))

;;; A salt is a salt.

(test-equal "every salt is a sha-512 prefix" "$6$"
  (substring (salt) 0 3))

;;; Every key a page writes must be one the answer file admits.  A page that
;;; wrote a top-level `kernel' would be rejected by validate-answers at the
;;; very end of the flow — after the operator had already committed a disk.

(for-each
 (lambda (step)
   (let* ((fields (page-fields step w))
          (w1 (page-apply step w (map field-value fields)))
          (unknown (filter (lambda (key) (not (memq key %known-keys)))
                           (map car (wizard-answers w1)))))
     (test-equal (format #f "step ~a writes only keys the answer file admits"
                         step)
       '() unknown)))
 %wizard-steps)

;;; A table is a control whose rows are data (docs/pages.md, "Tables").

(let* ((columns (list (list "Name" 'text)
                      (list "Kind" 'menu '("official" "mirror" "builder"))))
       (rows '(("sjtu" "mirror") ("local" "mirror")))
       (table (make-table "Substitutes" columns '(add remove up down) rows)))
  (test-equal "a table's kind is table" 'table (field-kind table))
  (test-equal "and its value is the rows, in order" rows (field-value table))
  (test-equal "its columns are carried" columns (field-columns table))
  (test-equal "so are the actions the page allows" '(add remove up down)
    (field-actions table))
  (test-equal "a plain field has no columns" #f (field-columns (make-field "x" 'text "v" '())))
  (test-equal "and no actions" #f (field-actions (make-field "x" 'text "v" '())))
  ;; Replacing a table's value keeps its columns and actions: the wizard keeps
  ;; the shape of the control and swaps only the data.
  (let ((replaced (field-with-value table '(("one" "official")))))
    (test-equal "replacing a table's value keeps its columns" columns
      (field-columns replaced))
    (test-equal "and its actions" '(add remove up down)
      (field-actions replaced))
    (test-equal "and takes the new rows" '(("one" "official"))
      (field-value replaced))))

;;; NTP servers and SSH keys are tables: order is data for the first, and the
;;; second says where each key lands.

(let* ((fields (page-fields 'locale w))
       (table (find (lambda (f) (eq? (field-kind f) 'table)) fields)))
  (test-equal "the NTP servers are a table" 'table (field-kind table))
  (test-equal "with one column" 1 (length (field-columns table)))
  (test-equal "and reorder actions" '(add remove up down) (field-actions table)))

(let* ((w1 (page-apply 'locale w
                       (list "us" "UTC" "en_US.utf8" "Run as daemon"
                             '(("b.example") ("a.example")))))
       (ntp (assq-ref (wizard-answers w1) 'ntp)))
  (test-equal "server order is the answer's order"
    '("b.example" "a.example") (assq-ref ntp 'servers)))

(let* ((fields (page-fields 'users w))
       (table (find (lambda (f) (eq? (field-kind f) 'table)) fields)))
  (test-equal "the SSH keys are a table" 'table (field-kind table))
  (test-equal "with three columns" 3 (length (field-columns table)))
  (test-equal "and no reordering, which keys do not need"
    '(add remove) (field-actions table)))

;; A key marked `root' goes to root; one for the user does not.
(let* ((w1 (page-apply 'users w
                       (list "u" "p" "p" "r" "r" "key only"
                             '(("text" "root" "ssh-ed25519 AAAA root@k")
                               ("text" "user" "ssh-ed25519 BBBB user@k"))))))
  (test-equal "only the root-marked key reaches root-ssh-keys"
    '("ssh-ed25519 AAAA root@k")
    (assq-ref (wizard-answers w1) 'root-ssh-keys))

  ;; A key the row gave the user belongs on the user's entry, not in
  ;; root's list, and not nowhere (#106).
  (test-equal "a user-marked key reaches the user's entry (#106)"
    '("ssh-ed25519 BBBB user@k")
    (assq-ref (car (assq-ref (wizard-answers w1) 'users)) 'ssh-keys)))

(let* ((w1 (page-apply 'users w
                       (list "u" "p" "p" "r" "r" "disabled" "")))
       (user (car (assq-ref (wizard-answers w1) 'users))))
  ;; An empty list is no answer; the renderer skips an absent ssh-keys.
  (test-assert "no user key means no ssh-keys field (#106)"
    (not (assq 'ssh-keys user))))

;;; Storage is two levels — disks, then their partitions — because
;;; contract.md's storage.mounts is two levels: a disk owning partitions.
;;; docs/pages.md, "Additional disks and mount points".

(let* ((fields (page-fields 'storage w))
       (tables (filter (lambda (f) (eq? (field-kind f) 'table)) fields))
       (disks (car tables))
       (partitions (cadr tables)))
  (test-equal "storage carries a disk table and a partition table" 2
    (length tables))
  (test-equal "the disk table names devices and their consent"
    '("Device" "Erase" "Table type")
    (map car (field-columns disks)))
  (test-equal "the partition table starts by naming its disk"
    "Disk" (car (car (field-columns partitions))))
  (test-assert "a disk row is edited on its own page"
    (memq 'edit (field-actions disks)))
  (test-assert "a partition can be reordered, because mount order is data"
    (memq 'up (field-actions partitions)))
  (test-assert "both tables declare detail columns for their row pages"
    (and (pair? (field-detail disks)) (pair? (field-detail partitions)))))

;; The answer keeps the two levels too: a disk with its own consent, and the
;; partitions that name it.
(let* ((fresh (make-wizard))
       (fields (page-fields 'storage fresh))
       (values (map field-value fields))
       ;; set the two tables and the consent, in page-fields order
       ;;   10 disks, 12 partitions, 14 erase
       (with-tables
        (append (list-head values 10)
                (list '(("/dev/sdb" "yes" "gpt")))
                (list (list-ref values 11))
                (list '(("/dev/sdb" "/data" "btrfs" "0")))
                (list-tail values 13)))
       (with-consent (append (list-head with-tables 14) (list "yes")))
       (storage (assq-ref (wizard-answers
                           (page-apply 'storage fresh with-consent))
                          'storage))
       (mounts (assq-ref storage 'mounts))
       (first (and (pair? mounts) (car mounts))))
  (test-equal "the additional disk reaches the answer" "/dev/sdb"
    (assq-ref first 'device))
  (test-assert "with its own consent" (assq-ref first 'erase))
  (test-equal "and its partitions are attributed by device"
    "/data"
    (assq-ref (car (assq-ref first 'partitions)) 'mount-point))
  (test-equal "the system disk's consent is one boolean" #t
    (assq-ref storage 'erase)))

;; The partition row's seventh detail cell is the gnu-directory mark.  It has
;; to reach the answer as a boolean, because that is what render.scm reads to
;; derive the two file systems the mark adds.
(let* ((fresh (make-wizard))
       (fields (page-fields 'storage fresh))
       (values (map field-value fields))
       (with-tables
        (append (list-head values 10)
                (list '(("/dev/sdb" "yes" "gpt")))
                (list (list-ref values 11))
                ;; (Disk Mount-point Filesystem Size Options Encrypt Gnu-directory)
                (list '(("/dev/sdb" "/data" "btrfs" "0" "" "no" "yes")))
                (list-tail values 13)))
       (with-consent (append (list-head with-tables 14) (list "yes")))
       (storage (assq-ref (wizard-answers
                           (page-apply 'storage fresh with-consent))
                          'storage))
       (partition (car (assq-ref (car (assq-ref storage 'mounts))
                                 'partitions))))
  (test-assert "a ticked gnu-directory cell reaches the answer"
    (assq-ref partition 'gnu-directory)))

;;; The gnu-directory hint.  Four states: what the operator decided crossed
;;; with what the partition already holds.  The box is never pre-selected --
;;; a directory that happens to be there is information, not consent -- and
;;; the unchecked state with nothing to report says nothing, rather than
;;; putting "nothing will happen" on the one line the page has for it.

(test-equal "a ticked box on an empty partition promises a new directory"
  "will create the /gnu directory and its subdirectories under this partition"
  (gnu-directory-hint #f #t))

(test-equal "a ticked box on a partition that already has one promises reuse"
  "will reuse the existing /gnu directory under this partition"
  (gnu-directory-hint #t #t))

(test-equal "an unticked box reports a directory it found, and decides nothing"
  "a /gnu directory was found under this partition"
  (gnu-directory-hint #t #f))

(test-equal "an unticked box with nothing there says nothing at all"
  ""
  (gnu-directory-hint #f #f))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
