(in-package #:cl-stack-icu4j/tests)

;;; Jar SHA-256 verification (cl-stack-icu4j#10): fail closed, the only way
;;; past a mismatch is the USE-UNVERIFIED-JAR restart. Runs on every Lisp.

(defparameter +abc-sha256+
  "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  "FIPS 180-2 test vector: SHA-256(\"abc\").")

(defun %temp-file (octets)
  (let ((path (uiop:with-temporary-file (:pathname p :keep t :type "jar") p)))
    (with-open-file (out path :direction :output :if-exists :supersede
                              :element-type '(unsigned-byte 8))
      (write-sequence (coerce octets '(vector (unsigned-byte 8))) out))
    path))

(defmacro with-temp-jar ((var octets) &body body)
  `(let ((,var (%temp-file ,octets)))
     (unwind-protect (progn ,@body)
       (uiop:delete-file-if-exists ,var))))

(defparameter +abc+ (map 'vector #'char-code "abc"))
(defparameter +abd+ (map 'vector #'char-code "abd"))

(deftest good-jar-verifies
  (with-temp-jar (p +abc+)
    (ok (equal p (verify-icu4j-jar p :expected +abc-sha256+)))
    (ok (equal p (verify-icu4j-jar p :expected (string-upcase +abc-sha256+)))
        "hex comparison ignores case")))

(deftest no-crypto-backend-needed
  ;; #13: the jar is checked with crypto-protocol's built-in SHA-256; no
  ;; crypto backend (ironclad) in the load closure.
  (ok (not (member "crypto-backend-ironclad"
                   (asdf:system-depends-on (asdf:find-system "cl-stack-icu4j"))
                   :test #'equal)))
  (ok (not (asdf:component-loaded-p "crypto-backend-ironclad"))
      "loading cl-stack-icu4j and its tests did not load ironclad's backend")
  (let ((crypto-protocol:*crypto-backend* nil))
    (with-temp-jar (p +abc+)
      (ok (equal p (verify-icu4j-jar p :expected +abc-sha256+))))))

(deftest large-file-hash-streams
  ;; More than one 64 KiB read buffer.
  (let ((data (make-array 200000 :element-type '(unsigned-byte 8))))
    (dotimes (i (length data)) (setf (aref data i) (mod i 251)))
    (with-temp-jar (p data)
      (ok (string-equal
           (cl-stack-icu4j::%file-sha256-hex p)
           (string-downcase
            (encoding-protocol:encode (crypto-protocol:digest data :algorithm :sha256)
                                      :encoding :base16)))))))

(deftest tampered-jar-refused
  (with-temp-jar (p +abd+)
    (ok (signals (verify-icu4j-jar p :expected +abc-sha256+)
                 'icu4j-checksum-mismatch))
    (ok (signals (verify-icu4j-jar p :expected +abc-sha256+) 'icu4j-error)
        "mismatch is an icu4j-error")
    (let ((c (handler-case (verify-icu4j-jar p :expected +abc-sha256+)
               (icu4j-checksum-mismatch (c) c))))
      (ok (string= +abc-sha256+ (icu4j-checksum-mismatch-expected c)))
      (ok (string/= +abc-sha256+ (icu4j-checksum-mismatch-actual c)))
      (ok (equal p (icu4j-checksum-mismatch-path c))))))

;;; #17: Maven Central answers 429 at times. A loopback server stands in for it.

(defun %serve-replies (listener replies count)
  "Answer one connection of LISTENER with each of REPLIES. (CAR COUNT) counts them."
  (dolist (reply replies)
    (let* ((socket (usocket:socket-accept listener :element-type '(unsigned-byte 8)))
           (stream (usocket:socket-stream socket)))
      (unwind-protect
           (progn
             ;; the request head, up to its empty line
             (loop with last = '()
                   for octet = (read-byte stream nil nil)
                   while octet
                   do (setf last (cons octet (subseq last 0 (min 3 (length last)))))
                   until (equal last '(10 13 10 13)))
             (write-sequence (map '(vector (unsigned-byte 8)) #'char-code reply) stream)
             (finish-output stream)
             (incf (car count)))
        (usocket:socket-close socket)))))

(defun %reply (status body &rest headers)
  (format nil "HTTP/1.1 ~A~C~C~{~A~C~C~}Content-Length: ~D~C~CConnection: close~C~C~C~C~A"
          status #\Return #\Newline
          (loop for header in headers append (list header #\Return #\Newline))
          (length body) #\Return #\Newline #\Return #\Newline #\Return #\Newline body))

(defun %download-from (replies)
  "Download a jar whose digest is that of \"abc\" from a server that gives REPLIES.
→ :OK or the condition, how many replies went out, and whether DEST is there."
  (let* ((listener (usocket:socket-listen "127.0.0.1" 0 :reuse-address t
                                                        :element-type '(unsigned-byte 8)))
         (count (list 0))
         (server (stack-concurrency:make-thread
                  (lambda () (ignore-errors (%serve-replies listener replies count)))
                  :name "jar server"))
         (dest (%temp-file '())))
    (uiop:delete-file-if-exists dest)
    (unwind-protect
         (let ((cl-stack-icu4j::*icu4j-maven-url*
                 (format nil "http://127.0.0.1:~D/icu4j.jar" (usocket:get-local-port listener)))
               (cl-stack-icu4j::*icu4j-sha256* +abc-sha256+))
           (values (handler-case (progn (cl-stack-icu4j::%download-jar dest) :ok)
                     (error (e) e))
                   (car count)
                   (and (probe-file dest) t)))
      (usocket:socket-close listener)
      (ignore-errors (stack-concurrency:join-thread server :timeout 5))
      (uiop:delete-file-if-exists dest))))

(deftest-parametrize download-tries-again
    ((replies result sent there)
     ((list (%reply "200 OK" "abc")) :ok 1 t)
     ((list (%reply "429 Too Many Requests" "slow down" "Retry-After: 1")
            (%reply "503 Service Unavailable" "")
            (%reply "200 OK" "abc"))
      :ok 3 t)
     ;; a refused file is not asked for again, and a wrong jar is not kept
     ((list (%reply "404 Not Found" "")) 'error 1 nil)
     ((list (%reply "429 Too Many Requests" "") (%reply "200 OK" "abd"))
      'icu4j-checksum-mismatch 2 nil))
  (multiple-value-bind (got count there-p) (%download-from replies)
    (ok (if (eq result :ok) (eq :ok got) (typep got result)) (format nil "~A" got))
    (ok (eql sent count))
    (ok (eq there there-p))))

(deftest pinned-digest-refuses-other-file
  ;; Default EXPECTED is the pinned ICU4J digest: any other file is refused.
  (with-temp-jar (p +abc+)
    (ok (signals (verify-icu4j-jar p) 'icu4j-checksum-mismatch))))

(deftest override-restart-is-explicit
  (with-temp-jar (p +abd+)
    (let ((restarts '()))
      (ok (equal p
                 (handler-bind ((icu4j-checksum-mismatch
                                  (lambda (c)
                                    (setf restarts (mapcar #'restart-name
                                                           (compute-restarts c)))
                                    (invoke-restart 'use-unverified-jar))))
                   (verify-icu4j-jar p :expected +abc-sha256+)))
          "USE-UNVERIFIED-JAR loads the jar anyway")
      (ok (member 'use-unverified-jar restarts)))
    ;; Without a handler nothing continues: no warning-and-proceed path.
    (ok (null (handler-case
                  (progn (verify-icu4j-jar p :expected +abc-sha256+) t)
                (icu4j-checksum-mismatch () nil))))))

(deftest real-jar-tamper
  ;; When the pinned jar is present (ABCL CI fetches it to lib/), it verifies,
  ;; and a copy with one extra byte is refused.
  (let ((lib (cl-stack-icu4j::%lib-jar-path)))
    (if (and lib (probe-file lib))
        (let ((octets (with-open-file (in lib :element-type '(unsigned-byte 8))
                        (let ((v (make-array (file-length in)
                                             :element-type '(unsigned-byte 8))))
                          (read-sequence v in)
                          v))))
          (ok (equal lib (verify-icu4j-jar lib)) "pinned jar verifies")
          (with-temp-jar (p (concatenate '(vector (unsigned-byte 8)) octets #(0)))
            (ok (signals (verify-icu4j-jar p) 'icu4j-checksum-mismatch)
                "tampered copy refused")))
        (skip "lib/icu4j jar not present"))))
