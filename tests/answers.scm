;;; tests/answers.scm — answer-file validation tests.
;;; Copyright © 2026 Zhen-Lin Huo <zhen-lin.huo@gmx.com>
;;;
;;; This file is part of Gradus.

(use-modules (srfi srfi-64)
             (srfi srfi-13)
             (srfi srfi-35)
             ((guix utils) #:select (call-with-temporary-directory))
             (gradus answers))

(define (with-key key value alist)
  "Shadow an existing key so that assq-ref finds the replacement first."
  (acons key value alist))

(define runner (test-runner-simple))
(test-with-runner runner

  (define minimal
    '((schema-version . 1)
      (profile . "headless")
      (storage (mode . simple) (disk . "/dev/vda"))
      (users ((name . "tester") (group . "users")))))


  (test-assert "a minimal answer file validates"
    (validate-answers (copy-tree minimal)))

  (test-assert "an unknown key is rejected"
    (catch #t
      (lambda ()
        (validate-answers (append minimal '((secrets . "none"))))
        #f)
      (lambda args #t)))

  (test-assert "a missing required key is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         '((schema-version . 1) (profile . "headless")))
        #f)
      (lambda args #t)))

  (test-assert "an unknown profile is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal '((profile . "appliance"))))
        #f)
      (lambda args #t)))

  (test-assert "schema-version 0 is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal '((schema-version . 0))))
        #f)
      (lambda args #t)))

  (test-assert "an unsupported storage mode is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal '((storage (mode . raid) (disk . "/dev/vda")))))
        #f)
      (lambda args #t)))

  (test-assert "LVM with encryption is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal
                 '((storage (mode . lvm) (disk . "/dev/vda")
                            (encryption (mode . luks) (name . "cryptroot")
                                        (passphrase . "secret"))))))
        #f)
      (lambda args #t)))

  (test-assert "encryption with a swap partition is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal
                 '((storage (mode . simple) (disk . "/dev/vda") (swap-size . 1024)
                            (encryption (mode . luks) (name . "cryptroot")
                                        (passphrase . "secret"))))))
        #f)
      (lambda args #t)))

  (test-assert "encryption without a passphrase is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal
                 '((storage (mode . simple) (disk . "/dev/vda")
                            (encryption (mode . luks) (name . "cryptroot"))))))
        #f)
      (lambda args #t)))

  (test-assert "an empty users list is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append minimal '((users ()))))
        #f)
      (lambda args #t))))


(test-with-runner runner
  (test-assert "a terminal GRUB does not know is refused"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'boot '((bootloader . grub-efi)
                           (terminal-outputs console klingon))
                   minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a rejected answer explains itself instead of failing on a struct"
    (let ((message
           (call/cc
            (lambda (k)
              (with-exception-handler
               (lambda (obj)
                 (k (if (message-condition? obj) (condition-message obj) #f)))
               (lambda ()
                 (validate-answers
                  (list (cons 'schema-version 1)
                        (cons 'profile "headless")
                        (cons 'storage '((mode . simple) (disk . "/dev/vda")))
                        (cons 'users '((name . "t") (group . "users")))
                        (cons 'boot '((bootloader . grub-efi)
                                      (terminal-outputs console klingon)))))
                 #f))))))
      (and (string? message)
           (string-contains message "unknown terminal")))))

;; A complete valid answer form for the tests below: `minimal' only exists
;; inside the first test-with-runner block.
(define base-minimal
  '((schema-version . 1)
    (profile . "headless")
    (storage (mode . simple) (disk . "/dev/vda"))
    (users ((name . "tester") (group . "users")))))

(test-with-runner runner
  (test-assert "a misspelled substitute key is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'source '((substitutes ((url . "https://example.net/guix"))))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "the rejection names the source key"
    (let ((message
           (call/cc
            (lambda (k)
              (with-exception-handler
               (lambda (obj)
                 (k (if (message-condition? obj) (condition-message obj) #f)))
               (lambda ()
                 (validate-answers
                  (with-key 'source
                            '((substitutes ((url . "https://example.net/guix"))))
                            base-minimal))
                 #f))))))
      (and (string? message)
           (string-contains message "unknown source key")))))

(test-with-runner runner
  (test-assert "an unknown substitute kind is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'source
                   '((substitute-services
                      ((url . "https://example.net/guix") (kind . speedy))))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a substitute without a url is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'source '((substitute-services ((kind . mirror)))) base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a bare proxy string is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'proxy "http://proxy.example.net:3128" base-minimal))
        #f)
      (lambda args #t))))

;; docs/contract.md: a `builder' substitute service signs its own artefacts
;; and must carry a key; a `mirror' serves official store paths and needs
;; none.  Without the check the target silently refuses its substitutes.
(test-with-runner runner
  (test-assert "a builder substitute service needs a signing key"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'source
                   '((substitute-services
                      ((url . "https://cache.example.net") (kind . builder))))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a builder substitute service with a key validates"
    (begin
      (validate-answers
       (with-key 'source
                 '((substitute-services
                    ((url . "https://cache.example.net") (kind . builder)
                     (key . "cache.example.net.pub"))))
                 base-minimal))
      #t)))

(test-with-runner runner
  (test-assert "a mirror substitute service needs no key"
    (begin
      (validate-answers
       (with-key 'source
                 '((substitute-services
                    ((url . "https://ci.guix.gnu.org") (kind . mirror))))
                 base-minimal))
      #t)))

;; The interface name is written into a NetworkManager keyfile and onto the
;; wpa_supplicant command line: a newline there would inject a setting.
(test-with-runner runner
  (test-assert "a network interface name with a newline is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'network '((management . dhcp)
                              (interface . "eth0\nid=evil"))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a network interface name longer than 15 characters is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'network '((management . dhcp)
                              (interface . "averylonginterfacename"))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "an empty network interface name is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'network '((management . dhcp) (interface . ""))
                   base-minimal))
        #f)
      (lambda args #t))))

;; dhcpcd-service-type takes no DNS parameter: a name-server list on a DHCP
;; interface would be read and silently dropped, so the machine would install
;; with DNS the operator asked for and did not get.
(test-with-runner runner
  (test-assert "name-servers on a DHCP interface are refused, not dropped"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'network '((management . dhcp)
                              (name-servers "192.0.2.53"))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "name-servers on a static interface are accepted"
    (begin
      (validate-answers
       (cons (cons 'schema-version 2)
             (with-key 'network '((management . static)
                                  (address . "192.0.2.10/24")
                                  (gateway . "192.0.2.1")
                                  (name-servers "192.0.2.53"))
                       (filter (lambda (pair) (not (eq? (car pair) 'schema-version)))
                               base-minimal))))
      #t)))

(test-with-runner runner
  (test-assert "an unknown filesystem is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'storage '((mode . simple) (disk . "/dev/vda")
                              (filesystem . "zfs"))
                   base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "an unknown group is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'software '((package-groups . (nonexistent-group))) base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "a bundled group validates"
    (validate-answers
     (with-key 'software '((package-groups . (gateway_server console))) base-minimal))))

(test-with-runner runner
  (define (manifest-refused? path)
    (with-exception-handler
     (lambda (problem)
       (and (answers-error? problem)
            (string-contains (condition-message problem) "software.manifest")))
     (lambda ()
       (validate-answers
        (with-key 'software `((manifest . ,path)) base-minimal))
       #f)
     #:unwind? #t))

  (call-with-temporary-directory
   (lambda (directory)
     (define file (string-append directory "/selection.scm"))
     (define marker (string-append directory "/evaluated"))
     (define (refused? text)
       (call-with-output-file file (lambda (port) (display text port)))
       (manifest-refused? file))

     (test-assert "a missing manifest is refused" (manifest-refused? file))
     (test-assert "a directory is not a manifest" (manifest-refused? directory))
     (test-assert "an empty manifest path is refused" (manifest-refused? ""))
     (test-assert "the manifest path must be a string" (manifest-refused? 42))
     (test-assert "an empty file is refused" (refused? ""))
     (test-assert "a malformed manifest is refused"
       (refused? "(specifications->manifest (list \"hello\")"))
     (test-assert "a second manifest form is refused"
       (refused? "(specifications->manifest (list \"hello\"))\n(list)"))
     (test-assert "the argument must be a literal list form"
       (refused? "(specifications->manifest packages)"))
     (test-assert "a non-string item is refused"
       (refused? "(specifications->manifest (list \"hello\" 1))"))
     (test-assert "a computed item is refused"
       (refused? "(specifications->manifest (list (if #t \"hello\" \"git\")))"))
     (for-each
      (lambda (spec)
        (test-assert (format #f "invalid specification ~s is refused" spec)
          (refused? (format #f "(specifications->manifest (list ~s))" spec))))
      '("" "  " "hello@" "hello@:out" "hello:" "hello@99999" "hello:missing"))
     (let ((effect (format #f "(call-with-output-file ~s close-port)" marker)))
       (test-assert "a Scheme program is refused"
         (refused? (format #f "(begin ~a (specifications->manifest (list)))"
                           effect)))
       (test-assert "even an enabled reader cannot run manifest code"
         (with-fluids ((read-eval? #t))
           (refused? (string-append "(specifications->manifest (list)) #."
                                    effect))))
       (test-assert "no manifest form ran" (not (file-exists? marker)))))))

(test-with-runner runner
  (test-assert "an unknown software key is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (with-key 'software '((patternz . ())) base-minimal))
        #f)
      (lambda args #t))))

(test-with-runner runner
  (test-assert "the contract's source and proxy shapes validate"
    (validate-answers
     (copy-tree
      (append base-minimal
              '((source
                 (substitute-services
                  ((url . "https://mirror.example/guix") (kind . mirror))))
                (proxy (http . "http://proxy.example.net:3128")
                       (https . "http://proxy.example.net:3128")
                       (no-proxy . ("localhost" "cache.example.net")))))))))


(test-with-runner runner

  (define (desktop-form profile environments)
    `((schema-version . 1)
      (profile . ,profile)
      (storage (mode . simple) (disk . "/dev/vda"))
      (users ((name . "tester") (group . "users")))
      ,@(if environments
            `((desktop (environments ,@environments)))
            '())))

  (test-assert "a desktop environment validates"
    (validate-answers (desktop-form "desktop" '(gnome sway))))

  (test-assert "an unknown desktop environment is rejected"
    (catch #t
      (lambda ()
        (validate-answers (desktop-form "desktop" '(kde)))
        #f)
      (lambda args #t)))

  (test-assert "headless with an environment is rejected"
    (catch #t
      (lambda ()
        (validate-answers (desktop-form "headless" '(gnome)))
        #f)
      (lambda args #t)))

  (test-assert "profile desktop without an environment is rejected"
    (catch #t
      (lambda ()
        (validate-answers (desktop-form "desktop" '()))
        #f)
      (lambda args #t)))

  (test-assert "custom accepts an environment"
    (validate-answers (desktop-form "custom" '(i3))))

  (test-assert "a misspelled desktop key is rejected"
    (catch #t
      (lambda ()
        (validate-answers
         (append (desktop-form "desktop" '())
                 '((environmentsz . (gnome)))))
        #f)
      (lambda args #t)))

  ;; --- schema version 2 ------------------------------------------------

  (define (v2 sections)
    "A schema-2 answer form: the required keys plus SECTIONS, each a
top-level entry such as (ntp (policy . daemon))."
    (append `((schema-version . 2)
              (profile . "headless")
              (storage (mode . simple) (disk . "/dev/vda"))
              (users ((name . "tester") (group . "users"))))
            sections))

  (define (storage-form storage)
    "A schema-2 answer form whose storage section is STORAGE."
    `((schema-version . 2)
      (profile . "headless")
      (storage . ,storage)
      (users ((name . "tester") (group . "users")))))

  (define (rejected form)
    (catch #t
      (lambda () (validate-answers form) #f)
      (lambda args #t)))


  (define (mounts-test device . partitions)
    "A schema-2 answer form whose storage section mounts DEVICE at these
PARTITIONS.  DEVICE may be #f to build an entry that names no disk."
    (let ((entry (append (if device (list (cons 'device device)) '())
                         (list (cons 'erase #t)
                               (cons 'partitions partitions)))))
      (storage-form `((mode . simple) (disk . "/dev/vda")
                      (mounts ,entry)))))

  (define (schema-1 . sections)
    "A schema-1 answer form with SECTIONS appended."
    (append `((schema-version . 1)
              (profile . "headless")
              (storage (mode . simple) (disk . "/dev/vda"))
              (users ((name . "tester") (group . "users"))))
            sections))

  (test-assert "schema-version 3 is refused"
    (rejected (acons 'schema-version 3
                     (cdr (schema-1)))))

  (test-assert "schema 2 keys under schema-version 1 are refused"
    (rejected (schema-1 '(ntp (policy . daemon)))))

  (test-assert "the same file under schema-version 2 validates"
    (validate-answers (v2 '((ntp (policy . daemon))))))

  (test-assert "ntp policy off validates"
    (validate-answers (v2 '((ntp (policy . off))))))

  (test-assert "ntp policy once with servers validates"
    (validate-answers
     (v2 '((ntp (policy . once) (servers . ("time.example.net")))))))

  (test-assert "an unknown ntp policy is refused"
    (rejected (v2 '((ntp (policy . sometimes))))))

  (test-assert "ntp servers must be a list"
    (rejected (v2 '((ntp (policy . daemon) (servers . "time.example.net"))))))

  (test-assert "static networking without an address is refused"
    (rejected (v2 '((network (management . static) (interface . "eno1")
                             (gateway . "192.0.2.1"))))))

  (test-assert "a static address outside CIDR form is refused"
    (rejected (v2 '((network (management . static) (interface . "eno1")
                             (address . "192.0.2.10") (gateway . "192.0.2.1"))))))

  (test-assert "a static address with a bad prefix is refused"
    (rejected (v2 '((network (management . static) (interface . "eno1")
                             (address . "192.0.2.10/64")
                             (gateway . "192.0.2.1"))))))

  (test-assert "an address on a DHCP interface is refused"
    (rejected (v2 '((network (management . dhcp) (interface . "eno1")
                             (address . "192.0.2.10/24"))))))

  (test-assert "static networking with address, gateway and DNS validates"
    (validate-answers
     (v2 '((network (management . static) (interface . "eno1")
                    (address . "192.0.2.10/24") (gateway . "192.0.2.1")
                    (name-servers . ("192.0.2.53" "1.1.1.1")))))))

  (test-assert "an unknown network key is refused"
    (rejected (v2 '((network (management . dhcp) (interface . "eno1")
                             (mtu . 1500))))))

  ;; --- wireless and 802.1X (C2-2) -------------------------------------

  (test-assert "a secure wireless connection without an SSID is refused"
    (rejected (v2 '((network (management . dhcp) (kind . wireless)
                             (interface . "wlp1s0") (security . wpa-psk)
                             (passphrase . "s3cret"))))))

  (test-assert "a WPA-PSK connection without a passphrase is refused"
    (rejected (v2 '((network (management . dhcp) (kind . wireless)
                             (interface . "wlp1s0") (security . wpa-psk)
                             (ssid . "ExampleNet"))))))

  (test-assert "a passphrase outside wpa-psk is refused rather than dropped"
    (rejected (v2 '((network (management . dhcp) (interface . "eno1")
                             (security . none) (passphrase . "s3cret"))))))

  (test-assert "a complete WPA-PSK connection validates"
    (validate-answers
     (v2 '((network (management . dhcp) (kind . wireless)
                    (interface . "wlp1s0") (security . wpa-psk)
                    (ssid . "ExampleNet") (passphrase . "s3cret"))))))

  (test-assert "an unknown network kind is refused"
    (rejected (v2 '((network (management . dhcp) (kind . carrier-pigeon)
                             (interface . "eno1"))))))

  (test-assert "a detected interface kind validates"
    (validate-answers
     (v2 '((network (management . dhcp) (kind . bridge)
                    (interface . "br0"))))))

  (test-assert "a non-boolean persist-credentials is refused"
    (rejected (v2 '((network (management . dhcp) (interface . "eno1")
                             (persist-credentials . "yes"))))))

  (test-assert "persisting credentials on a headless target is refused"
    (rejected (v2 '((network (management . dhcp) (kind . wireless)
                             (interface . "wlp1s0") (security . wpa-psk)
                             (ssid . "ExampleNet") (passphrase . "s3cret")
                             (persist-credentials . #t))))))

  (test-assert "persisting credentials on a desktop validates"
    (validate-answers
     (append `((schema-version . 2)
               (profile . "desktop")
               (storage (mode . simple) (disk . "/dev/vda"))
               (users ((name . "tester") (group . "users")))
               (desktop (environments . (gnome)))
               (network (management . dhcp) (kind . wireless)
                        (interface . "wlp1s0")
                        (security . wpa-psk)
                        (ssid . "ExampleNet")
                        (passphrase . "s3cret")
                        (persist-credentials . #t)))
             '())))

  (test-assert "wpa-eap still needs its section and identity"
    (rejected (v2 '((network (management . dhcp) (kind . wireless)
                             (interface . "wlp1s0") (security . wpa-eap)
                             (ssid . "CorpWifi"))))))

  (test-assert "root-ssh key-only without a key is refused"
    (rejected (v2 '((root-ssh . key-only)))))

  (test-assert "root-ssh key-only with a key validates"
    (validate-answers
     (v2 '((root-ssh . key-only)
           (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation")))))

  (test-assert "root-ssh password without a key validates"
    (validate-answers (v2 '((root-ssh . password)))))

  (test-assert "an unknown root-ssh policy is refused"
    (rejected (v2 '((root-ssh . always)))))

  (define (users-form users)
    "A schema-2 answer form whose users list carries the single entry USERS."
    `((schema-version . 2)
      (profile . "headless")
      (storage (mode . simple) (disk . "/dev/vda"))
      (users ,users)))

  (test-assert "a user's ssh key validates"
    (validate-answers
     (users-form '((name . "tester") (group . "users")
                   (ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation")))))

  ;; A key Guix cannot parse fails the install inside the authorized-keys
  ;; derivation, which names neither the user nor the key; the check at the
  ;; boundary does (#106).
  (test-assert "a malformed user key is refused (#106)"
    (rejected
     (users-form '((name . "tester") (group . "users") (ssh-keys "not a key")))))

  (test-assert "the refusal names the user the bad key belongs to (#106)"
    (let ((message
           (call/cc
            (lambda (k)
              (with-exception-handler
               (lambda (obj)
                 (k (if (message-condition? obj) (condition-message obj) #f)))
               (lambda ()
                 (validate-answers
                  (users-form '((name . "tester") (group . "users")
                                (ssh-keys "not a key"))))
                 #f))))))
      (and (string? message)
           (string-contains message "tester"))))

  (test-assert "an unknown partition table type is refused"
    (rejected (storage-form '((mode . simple) (disk . "/dev/vda")
                              (table-type . mbr)))))

  (test-assert "msdos is accepted as a table type"
    (validate-answers
     (storage-form '((mode . simple) (disk . "/dev/vda")
                     (table-type . msdos)))))

  (test-assert "root mount options must be a string"
    (rejected (storage-form '((mode . simple) (disk . "/dev/vda")
                              (options . 42)))))

  (test-assert "a string of root mount options validates"
    (validate-answers
     (storage-form '((mode . simple) (disk . "/dev/vda")
                     (options . "noatime,compress=zstd:3")))))

  (test-assert "a mount point that is not absolute is refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "gnu") (size . 0)
                             (filesystem . "btrfs")))))

  (test-assert "the system disk mount points are refused on another disk"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/") (size . 0)
                             (filesystem . "ext4")))))

  (test-assert "a mount point declared twice is refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/gnu") (size . 0)
                             (filesystem . "btrfs"))
                           `((mount-point . "/gnu") (size . 0)
                             (filesystem . "ext4")))))

  (test-assert "a mount point nested inside another of the same disk is refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/data") (size . 0)
                             (filesystem . "ext4"))
                           `((mount-point . "/data/store") (size . 0)
                             (filesystem . "ext4")))))

  (test-assert "an unknown filesystem on a mount point is refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/gnu") (size . 0)
                             (filesystem . "zfs")))))

  (test-assert "subvolumes on a non-btrfs mount point are refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/gnu") (size . 0)
                             (filesystem . "ext4")
                             (subvolumes ((name . "home")
                                          (mount-point . "/home")))))))

  (test-assert "a btrfs mount point with subvolumes validates"
    (validate-answers
     (mounts-test "/dev/sdb"
                  `((mount-point . "/gnu") (size . 0)
                    (filesystem . "btrfs")
                    (options . "compress=zstd:3,noatime")
                    (subvolumes ((name . "home")
                                 (mount-point . "/home")))))))

  (test-assert "a mount point without a device is refused"
    (rejected (mounts-test #f
                           `((mount-point . "/gnu") (size . 0)
                             (filesystem . "btrfs")))))

  (test-assert "a negative partition size is refused"
    (rejected (mounts-test "/dev/sdb"
                           `((mount-point . "/gnu") (size . -1)
                             (filesystem . "btrfs")))))

  (test-assert "an erase consent that is not a boolean is refused"
    (rejected
     (storage-form
      '((mode . simple) (disk . "/dev/vda")
        (mounts ((device . "/dev/sdb") (erase . "yes")
                 (partitions ((mount-point . "/gnu") (size . 0)
                              (filesystem . btrfs)))))))))

  (test-assert "a file with a relative destination is refused"
    (rejected (v2 '((files ((source . "ca.pem")
                            (destination . "etc/ssl/ca.pem")))))))

  (test-assert "a file with a bad mode is refused"
    (rejected (v2 '((files ((source . "ca.pem")
                            (destination . "/etc/ssl/ca.pem")
                            (mode . "xyz")))))))

  (test-assert "a file with an absolute destination and an octal mode validates"
    (validate-answers
     (v2 '((files ((source . "ca.pem")
                   (destination . "/etc/ssl/certs/site.pem")
                   (owner . "root:root")
                   (mode . "0644")))))))

  (test-assert "an unknown files key is refused"
    (rejected (v2 '((files ((source . "ca.pem")
                            (destination . "/etc/x")
                            (perm . "0644")))))))

  (test-assert "an empty script path is refused"
    (rejected (v2 '((scripts (pre-install . ""))))))

  (test-assert "an unknown scripts key is refused"
    (rejected (v2 '((scripts (pre . "/tmp/pre.sh"))))))

  (test-assert "both script paths validate"
    (validate-answers
     (v2 '((scripts (pre-install . "/tmp/pre.sh")
                    (post-install . "/tmp/post.sh"))))))

  ;; --- the document is the specification --------------------------------

  (define (contract-example)
    "The example answer file in docs/contract.md, read as data.  The document
decides what the software accepts: if its own example does not validate, the
document is wrong, not the software."
    (let* ((text (call-with-input-file "docs/contract.md"
                   (lambda (port)
                     (let loop ((chars '()))
                       (let ((char (read-char port)))
                         (if (eof-object? char)
                             (list->string (reverse chars))
                             (loop (cons char chars))))))))
           (start (string-contains text "```scheme")))
      (and start (read (open-input-string (substring text (+ start 9)))))))

  (test-assert "the example in the contract is a valid answer file"
    (let ((example (contract-example)))
      (and example (validate-answers example))))

  (test-equal "the contract's example declares schema version 2"
    2 (assq-ref (or (contract-example) '()) 'schema-version))

  (test-assert "a list of certificates validates"
    (validate-answers
     (v2 '((source (tls-certificates . ("ca.pem" "other.pem")))))))

  (test-assert "a certificate that is not a file name is refused"
    (rejected (v2 '((source (tls-certificates . 42))))))

  (test-assert "an empty certificate list validates"
    (validate-answers (v2 '((source (tls-certificates . ()))))))

  ;; --- channels -----------------------------------------------------------

  (test-assert "a channel table validates"
    (validate-answers
     (v2 '((source (channels ((channel . "guix")
                              (pin . "d69c96f6c3e8b0d0e4b3e5e1a2c3d4e5f6a7b8c9"))))))))

  (test-assert "a channel without a pin validates"
    (validate-answers (v2 '((source (channels ((channel . "capsa"))))))))

  (test-assert "a branch name is refused as a pin"
    (rejected (v2 '((source (channels ((channel . "capsa") (pin . "master"))))))))

  (test-assert "a short commit-looking pin is refused"
    (rejected (v2 '((source (channels ((channel . "capsa") (pin . "abc123"))))))))

  (test-assert "a channel without a name is refused"
    (rejected (v2 '((source (channels ((pin . "d69c96f6c3e8b0d0e4b3e5e1a2c3d4e5f6a7b8c9"))))))))

  (test-assert "a channel string — the old shape — is refused"
    (rejected (v2 '((source (channels . "channels.scm"))))))

  ;; A key Guix cannot parse fails inside the authorized-keys derivation,
  ;; long after the answer file was accepted, naming nothing the operator
  ;; typed.  ed25519 blobs are a fixed 51 bytes, so their length settles it.
  (test-assert "a well formed root key is accepted"
    (validate-answers
     (v2 (list (cons (quote root-ssh) (quote key-only))
               (cons (quote root-ssh-keys)
                     (list (string-append
                            "ssh-ed25519 "
                            "AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT"
                            " tester@vm")))))))

  (test-assert "a root key of the wrong length is refused"
    (rejected
     (v2 (list (cons (quote root-ssh) (quote key-only))
               (cons (quote root-ssh-keys)
                     (list "ssh-ed25519 AAAANotAKeyAtAllButStillAlphanumeric tester@vm"))))))

  (test-assert "a root key of an unknown type is refused"
    (rejected
     (v2 (list (cons (quote root-ssh) (quote key-only))
               (cons (quote root-ssh-keys)
                     (list "ssh-quantum AAAA tester@vm"))))))

  ;; UEFI firmware finds its loader through a GPT entry: an msdos table would
  ;; install a system that never starts.  BIOS is the tolerant side and is not
  ;; refused either way (docs/contract.md, "Partition table").
  (define (table-form bootloader table)
    `((schema-version . 2)
      (profile . "headless")
      (storage (mode . simple) (disk . "/dev/vda") (table-type . ,table))
      (boot (bootloader . ,bootloader))
      (users ((name . "tester") (group . "users")))))

  (test-assert "UEFI with an msdos table is refused"
    (rejected (table-form 'grub-efi 'msdos)))

  (test-assert "BIOS with an msdos table is accepted"
    (validate-answers (table-form 'grub-bios 'msdos)))

  (test-assert "UEFI with a GPT table is accepted"
    (validate-answers (table-form 'grub-efi 'gpt)))

  ;; The LVM layout is written with a GPT table (a BIOS boot partition or an
  ;; ESP before the physical volume), so an msdos request is refused rather
  ;; than silently ignored.
  (test-assert "LVM with an msdos table is refused"
    (rejected
     `((schema-version . 2)
       (profile . "headless")
       (storage (mode . lvm) (disk . "/dev/vda") (table-type . msdos)
                (volumes ((name . "root") (type . "ext4"))))
       (boot (bootloader . grub-bios))
       (users ((name . "tester") (group . "users"))))))

  ;; The kernel is emitted by name into the declaration, whose imports bind
  ;; (gnu packages linux): a kernel that module does not resolve is refused
  ;; while the answers are read, before a disk is written (docs/contract.md,
  ;; boot.kernel).
  (define (boot-option key value)
    (v2 `((boot (bootloader . grub-efi) (,key . ,value)))))

  (test-assert "a non-boolean menu flag is refused"
    (rejected (boot-option 'stop-at-menu 'yes)))
  (test-equal "released boot defaults warn without preventing installation"
    "warning: boot.keep-generations has no effect; no generations will be removed.\n"
    (let ((port (open-output-string)))
      (parameterize ((current-error-port port))
        (validate-answers
         (v2 '((boot (bootloader . grub-efi) (timeout . 5)
                     (stop-at-menu . #f) (keep-generations . 5))))))
      (get-output-string port)))
  (test-assert "a timeout of -1 waits indefinitely"
    (validate-answers (boot-option 'timeout -1)))
  (test-assert "a timeout below -1 is refused"
    (rejected (boot-option 'timeout -2)))
  (test-assert "a negative default entry is refused"
    (rejected (boot-option 'default-entry -1)))
  (test-assert "a fractional default entry is refused"
    (rejected (boot-option 'default-entry 1/2)))
  (test-assert "a false default entry is not an omitted entry"
    (rejected (boot-option 'default-entry #f)))
  (test-assert "update-nvram requires a boolean"
    (rejected (boot-option 'update-nvram 'no)))

  (test-assert "an unknown boot.kernel is refused"
    (rejected (v2 '((boot (bootloader . grub-efi)
                          (kernel . not-a-kernel))))))

  (test-assert "a known boot.kernel is accepted"
    (validate-answers
     (v2 '((boot (bootloader . grub-efi) (kernel . linux-libre))))))
)

;; The store's file system is the one the initrd must be able to mount before
;; anything else runs.  Which file system that is follows from the mount
;; points, and the longest one covering /gnu/store is the one that answers:
;; a /gnu partition outranks the root, and a /gnu/store volume outranks both.
(test-with-runner runner

  (define (answers-with storage)
    `((schema-version . 2) (profile . "headless") (storage . ,storage)))

  (test-equal "the root file system holds the store when nothing else claims it"
    '("/" . "ext4")
    (store-file-system
     (answers-with '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")))))

  (test-equal "a /gnu partition outranks the root"
    '("/gnu" . "btrfs")
    (store-file-system
     (answers-with
      '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")
        (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                 (partitions ((mount-point . "/gnu") (size . 0)
                              (filesystem . "btrfs")))))))))

  (test-equal "a /gnu/store volume outranks a /gnu partition"
    '("/gnu/store" . "btrfs")
    (store-file-system
     (answers-with
      '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")
        (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                 (partitions ((mount-point . "/gnu") (size . 0)
                              (filesystem . "ext4")))))
        (data-volumes ((mount-point . "/gnu/store")
                       (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                       (type . "btrfs")))))))

  ;; /gn must not pass for an ancestor of /gnu/store: a prefix test on raw
  ;; strings would let it, and the driver lookup would then answer for a file
  ;; system that holds nothing.
  (test-equal "a mount point that is only a string prefix does not hold the store"
    '("/" . "ext4")
    (store-file-system
     (answers-with
      '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")
        (data-volumes ((mount-point . "/gn")
                       (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                       (type . "zfs")))))))

  (test-assert "a volume that does not hold the store stays silent"
    (let ((answers
           (answers-with
            '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")
              (data-volumes ((mount-point . "/srv/data")
                             (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                             (type . "zfs")))))))
      (and (equal? '("/" . "ext4") (store-file-system answers))
           (not (store-driver-warning answers)))))

  (test-assert "a type no table names warns, naming the type and the mount point"
    (let ((warning
           (store-driver-warning
            (answers-with
             '((mode . simple) (disk . "/dev/vda") (filesystem . "ext4")
               (data-volumes ((mount-point . "/gnu/store")
                              (device . "uuid:1454237d-7923-4816-827a-3064eba2b19d")
                              (type . "zfs"))))))))
      (and warning
           (string-contains warning "zfs")
           (string-contains warning "/gnu/store"))))

  (test-assert "a type the table names raises no warning"
    (not (store-driver-warning
          (answers-with '((mode . simple) (disk . "/dev/vda") (filesystem . "btrfs")))))))

(test-with-runner runner
  ;; `gnu-directory` marks the one partition or data volume whose `gnu/`
  ;; subdirectory is the system's /gnu.  The arrangement the mark names is
  ;; derived rather than written, so what validation owns is which entries may
  ;; carry it at all: one system has one /gnu, the direct layout needs no mark,
  ;; and a mark whose subdirectory would land on the system disk names nothing
  ;; that is not already there.
  ;;
  ;; `with-key` prepends, so it cannot be used for `storage` -- minimal already
  ;; carries one and the validator refuses a duplicate key.  These build the
  ;; answers whole instead.
  (define (marked-answers storage)
    ;; schema-version 2: the mark is a key schema 1 never had, and a file
    ;; carrying it says so rather than claiming a shape it does not have.
    `((schema-version . 2)
      (profile . "headless")
      (storage . ,storage)
      (users ((name . "tester") (group . "users")))))

  (test-assert "a data volume marked as holding /gnu is accepted"
    (validate-answers
     (marked-answers
      '((mode . simple) (disk . "/dev/vda")
        (data-volumes ((device . "label:DATA")
                       (mount-point . "/data")
                       (type . "ext4")
                       (gnu-directory . #t)))))))

  (test-assert "a partition marked as holding /gnu is accepted"
    (validate-answers
     (marked-answers
      '((mode . simple) (disk . "/dev/vda")
        (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                 (partitions ((mount-point . "/data")
                              (size . 0)
                              (filesystem . "ext4")
                              (gnu-directory . #t)))))))))

  (test-assert "a mark on the entry already mounted at /gnu is refused"
    ;; That is the direct layout: the partition is /gnu, there is no subdirectory
    ;; to bind, and a mark there would derive a bind of /gnu over itself.
    (catch #t
      (lambda ()
        (validate-answers
         (marked-answers
          '((mode . simple) (disk . "/dev/vda")
            (data-volumes ((device . "label:DATA")
                           (mount-point . "/gnu")
                           (type . "ext4")
                           (gnu-directory . #t))))))
        #f)
      (lambda args #t)))

  (test-assert "a mark on the system disk's own mount point is refused"
    ;; mount-point / puts gnu/ on the root file system, which is the layout the
    ;; mark exists to avoid; deriving it would mount the root disk twice.
    (catch #t
      (lambda ()
        (validate-answers
         (marked-answers
          '((mode . simple) (disk . "/dev/vda")
            (data-volumes ((device . "label:DATA")
                           (mount-point . "/")
                           (type . "ext4")
                           (gnu-directory . #t))))))
        #f)
      (lambda args #t)))

  (test-assert "the mark declares schema 2 rather than claiming schema 1"
    ;; The mark is a key no released version had.  A file that carries it and
    ;; declares schema 1 is describing a shape schema 1 never had, so the
    ;; refusal names the version instead of leaving the reader to find the key.
    (catch #t
      (lambda ()
        (validate-answers
         '((schema-version . 1)
           (profile . "headless")
           (storage (mode . simple) (disk . "/dev/vda")
                    (data-volumes ((device . "label:DATA")
                                   (mount-point . "/data")
                                   (type . "ext4")
                                   (gnu-directory . #t))))
           (users ((name . "tester") (group . "users")))))
        #f)
      (lambda args #t)))

  (test-assert "a second mark is refused"
    ;; One system has one /gnu.  Two marks would derive two binds of /gnu and
    ;; the second would win by list order, silently.
    (catch #t
      (lambda ()
        (validate-answers
         (marked-answers
          '((mode . simple) (disk . "/dev/vda")
            (data-volumes ((device . "label:DATA")
                           (mount-point . "/data")
                           (type . "ext4")
                           (gnu-directory . #t))
                          ((device . "label:OTHER")
                           (mount-point . "/srv")
                           (type . "ext4")
                           (gnu-directory . #t))))))
        #f)
      (lambda args #t))))

(exit (if (zero? (test-runner-fail-count runner)) 0 1))
