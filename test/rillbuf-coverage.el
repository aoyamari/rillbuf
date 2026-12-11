;;; rillbuf-coverage.el --- Rendered coverage for make conformance  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Runs the snapshot tests and prints
;;
;;   Rendered: X/Y components, Z/W interactions
;;
;; X counts library components that appear in a snapshot whose Emacs buffer
;; matched its golden text, drawn by a renderer of their own (not shown as
;; unsupported or failing).  Y is the size of the library.  Interactions are
;; replayed from Emacs from M4 on; until then Z is 0.
;; With RILLBUF_COVERAGE_JSON=FILE the per-component result is also written
;; there, for the README table.

;;; Code:

(require 'rillbuf-test)
(require 'json)

(defun rillbuf-coverage-library ()
  "Component names of the library the sidecar renders with, in spec order."
  (let ((spec (json-parse-string
               (rillbuf-test-read (expand-file-name "bridge/library/rillbuf.json" rillbuf--root))
               :object-type 'alist)))
    (mapcar #'symbol-name (mapcar #'car (alist-get 'components spec)))))

(let* ((stats (ert-run-tests-batch "^rillbuf-snapshot/"))
       (library (rillbuf-coverage-library))
       (rendered (cl-remove-if-not
                  (lambda (c) (and (member c rillbuf-test-rendered-types)
                                   (not (member c rillbuf-test-failed-types))
                                   (gethash c rillbuf-components)))
                  library))
       (interactions-total 12)
       (interactions-passed 0))
  (when-let ((out (getenv "RILLBUF_COVERAGE_JSON")))
    (with-temp-file out
      (insert (json-serialize
               (list :components
                     (vconcat (mapcar (lambda (c)
                                        (list :name c
                                              :renderer (if (gethash c rillbuf-components) t :false)
                                              :snapshot (if (member c rendered) t :false)))
                                      library))
                     :interactions (list :passed interactions-passed
                                         :total interactions-total))))))
  (princ (format "Rendered: %d/%d components, %d/%d interactions%s\n"
                 (length rendered) (length library) interactions-passed interactions-total
                 (if (> (ert-stats-completed-unexpected stats) 0)
                     (format " (%d snapshot test%s failed)"
                             (ert-stats-completed-unexpected stats)
                             (if (= 1 (ert-stats-completed-unexpected stats)) "" "s"))
                   "")))
  (kill-emacs (if (> (ert-stats-completed-unexpected stats) 0) 1 0)))

;;; rillbuf-coverage.el ends here
