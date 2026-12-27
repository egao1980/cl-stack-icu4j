(defsystem "cl-stack-icu4j"
  :version "79.1.3"
  :description "ICU4J (79.1) Java interop for ABCL — classpath bootstrap + Lisp API"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("uiop" (:version "crypto-protocol" "0.6.0") "encoding-protocol")
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "classpath")
               (:file "java")
               (:file "unicode")
               (:file "i18n")
               (:file "l10n"))
  :in-order-to ((test-op (test-op "cl-stack-icu4j/tests")))
  :properties
  (:cl-repo (:provides ("cl-stack-icu4j"))))

(defsystem "cl-stack-icu4j/tests"
  :depends-on ("cl-stack-icu4j" "usocket" (:version "concurrency-protocol" "0.1.0")
               (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "checksum-test")
               (:file "smoke-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
