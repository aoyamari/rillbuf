;;; rillbuf-bridge.el --- The Node sidecar  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 aoyamari
;; SPDX-License-Identifier: MIT

;; This file is part of rillbuf: an OpenUI Lang renderer for Emacs.

;;; Commentary:

;; Each rillbuf buffer talks to its own sidecar (bridge/src/index.mjs), a Node
;; process that runs the official OpenUI runtime.  They exchange JSON lines
;; over pipes (docs/protocol.md). Output can arrive split mid-line or several
;; lines at a time, so the filter keeps the unfinished tail per process and
;; hands complete messages, in batches, to the handler the buffer registered.
;; The sidecar's stderr goes to the buffer " *rillbuf-bridge-log*".

;;; Code:

(require 'json)
(require 'subr-x)

(defgroup rillbuf-bridge nil
  "The Node sidecar of rillbuf."
  :group 'rillbuf
  :prefix "rillbuf-")

(defconst rillbuf--root
  (file-name-directory
   (directory-file-name (file-name-directory (or load-file-name buffer-file-name))))
  "The rillbuf checkout: the parent of the lisp/ folder.")

(defcustom rillbuf-node-program "node"
  "The Node.js executable (version 20 or newer) that runs the sidecar."
  :type 'string)

(defcustom rillbuf-bridge-script (expand-file-name "bridge/src/index.mjs" rillbuf--root)
  "The sidecar's entry point."
  :type 'file)

(defcustom rillbuf-library nil
  "LibrarySpec JSON file the sidecar renders with; nil means rillbuf.json."
  :type '(choice (const :tag "rillbuf.json" nil) file))

(defcustom rillbuf-coalesce-ms 40
  "While an answer streams, the sidecar sends at most a frame per this many ms."
  :type 'integer)

(defconst rillbuf-bridge-log-buffer " *rillbuf-bridge-log*"
  "Where the sidecars' stderr goes.")

(defun rillbuf-bridge-start (buffer handler &optional library)
  "Start a sidecar for BUFFER and return its process.
HANDLER is called in BUFFER with a list of messages (alists, in order) each time
some arrive, and with a synthetic `exit' message when the process ends.
LIBRARY is a LibrarySpec file, as `rillbuf-library'."
  (let* ((library (or library rillbuf-library))
         (proc (make-process
                :name "rillbuf-bridge"
                :command (append (list rillbuf-node-program rillbuf-bridge-script
                                       "--coalesce-ms" (number-to-string rillbuf-coalesce-ms))
                                 (when library (list "--library" (expand-file-name library))))
                :connection-type 'pipe
                :coding 'utf-8-unix
                :noquery t
                :stderr (get-buffer-create rillbuf-bridge-log-buffer)
                :filter #'rillbuf--bridge-filter
                :sentinel #'rillbuf--bridge-sentinel)))
    (process-put proc 'rillbuf-buffer buffer)
    (process-put proc 'rillbuf-handler handler)
    (process-put proc 'rillbuf-pending "")
    proc))

(defun rillbuf-bridge-live-p (proc)
  "Non-nil when PROC is a running sidecar."
  (and (processp proc) (process-live-p proc)))

(defun rillbuf-bridge-send (proc message)
  "Send MESSAGE, a plist such as (:type \"end\"), to sidecar PROC as JSON."
  (process-send-string proc (concat (json-serialize message) "\n")))

(defun rillbuf-bridge-stop (proc)
  "Stop sidecar PROC without reporting its exit."
  (when (processp proc)
    (process-put proc 'rillbuf-handler nil)
    (when (process-live-p proc) (delete-process proc))))

(defun rillbuf--bridge-log (format-string &rest args)
  "Append a line made from FORMAT-STRING and ARGS to the bridge log."
  (with-current-buffer (get-buffer-create rillbuf-bridge-log-buffer)
    (goto-char (point-max))
    (insert "[rillbuf] " (apply #'format format-string args) "\n")))

(defun rillbuf--bridge-deliver (proc messages)
  "Hand MESSAGES from PROC to its buffer's handler."
  (let ((buffer (process-get proc 'rillbuf-buffer))
        (handler (process-get proc 'rillbuf-handler)))
    (when (and handler messages (buffer-live-p buffer))
      (with-current-buffer buffer
        (funcall handler messages)))))

(defun rillbuf--bridge-filter (proc string)
  "Collect STRING from PROC; deliver every complete line as a parsed message."
  (save-match-data
    (let ((pending (concat (process-get proc 'rillbuf-pending) string))
          (start 0)
          messages)
      (while (string-match "\n" pending start)
        (let ((line (substring pending start (match-beginning 0))))
          (setq start (match-end 0))
          (unless (string-empty-p line)
            (condition-case err
                (push (json-parse-string line :object-type 'alist :array-type 'array
                                         :null-object nil :false-object nil)
                      messages)
              (error (rillbuf--bridge-log "unreadable line (%s): %.200s"
                                          (error-message-string err) line))))))
      (process-put proc 'rillbuf-pending (substring pending start))
      (rillbuf--bridge-deliver proc (nreverse messages)))))

(defun rillbuf--bridge-sentinel (proc event)
  "Report the end of PROC (EVENT says how) to its buffer as an `exit' message."
  (unless (process-live-p proc)
    (rillbuf--bridge-deliver proc `(((type . "exit") (message . ,(string-trim event)))))))

(provide 'rillbuf-bridge)
;;; rillbuf-bridge.el ends here
