;;; ai-islands.el --- Model requests for editor actions -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (llm "0.31.0"))
;; Keywords: convenience

;;; Commentary:
;; Editor actions supply their own input and own their destination buffer.
;; A profile chooses a backend.  START receives (PROFILE INSTRUCTION INPUT
;; OUTPUT FINISH), returns a zero-argument cancellation function, and calls
;; FINISH with (:status ok :text STRING) or (:status error :message STRING).

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'subr-x)

(defgroup ai-islands nil "Model-assisted editor actions." :group 'convenience)

(autoload 'ai-islands-llm-start "ai-islands-llm")
(autoload 'ai-islands-openai-provider "ai-islands-llm")

(defcustom ai-islands-profiles
  '((default :start ai-islands-llm-start :provider ai-islands-openai-provider))
  "Named backend settings.  The llm adapter takes a provider factory in :provider.
A factory takes no arguments and returns a configured Emacs llm provider."
  :type '(alist :key-type symbol :value-type plist))

(defcustom ai-islands-task-profiles nil
  "Map task symbols to profile names.  Unmapped tasks use the default profile."
  :type '(alist :key-type symbol :value-type symbol))

(cl-defstruct (ai-islands-request (:constructor ai-islands--request))
  callback stop timer result output)

(defun ai-islands--dispatch (request)
  "Deliver the terminal result of REQUEST exactly once."
  (when-let* ((callback (ai-islands-request-callback request)))
    (setf (ai-islands-request-callback request) nil
          (ai-islands-request-timer request) nil
          (ai-islands-request-stop request) nil)
    (funcall callback (ai-islands-request-result request))))

(defun ai-islands--finish (request result)
  "Queue RESULT for REQUEST, including synchronous backend failures."
  (unless (ai-islands-request-result request)
    (when (eq (plist-get result :status) 'ok)
      (setq result
            (condition-case err
                (let ((text (plist-get result :text)))
                  (unless (and (stringp text) (not (string-blank-p text)))
                    (error "The model returned no text"))
                  (list :status 'ok :value
                        (if (eq (ai-islands-request-output request) 'json)
                            (json-parse-string text :object-type 'alist :array-type 'list
                                               :null-object :null :false-object :false)
                          (string-trim text))))
              (error (list :status 'error :message (error-message-string err))))))
    (setf (ai-islands-request-result request) result
          (ai-islands-request-timer request)
          (run-at-time 0 nil #'ai-islands--dispatch request))))

;;;###autoload
(cl-defun ai-islands-generate (&key task instruction input (output 'text) on-finish)
  "Generate text or JSON for TASK from INSTRUCTION and INPUT.
Return a request immediately.  ON-FINISH receives one plist with :status
ok, error or cancelled, plus :value on success or :message on failure.
JSON objects use symbol-keyed alists and arrays use lists.  Callbacks must
capture the buffer they need.  A backend may complete synchronously but the
public callback always runs after this function returns."
  (cl-check-type on-finish function)
  (unless (memq output '(text json)) (error "Unsupported output type: %S" output))
  (let* ((request (ai-islands--request :callback on-finish :output output))
         (name (or (alist-get task ai-islands-task-profiles) 'default))
         (profile (alist-get name ai-islands-profiles)))
    (condition-case err
        (let ((start (plist-get profile :start)))
          (unless start (error "No backend configured for AI profile %s" name))
          (setf (ai-islands-request-stop request)
                (funcall start profile instruction input output
                         (apply-partially #'ai-islands--finish request))))
      (error (ai-islands--finish request (list :status 'error :message (error-message-string err)))))
    request))

(defun ai-islands-cancel (request)
  "Cancel REQUEST.  Discard late replies, including a queued success."
  (when (and request (ai-islands-request-callback request)
             (not (eq (plist-get (ai-islands-request-result request) :status) 'cancelled)))
    (when-let* ((timer (ai-islands-request-timer request))) (cancel-timer timer))
    (setf (ai-islands-request-result request) nil)
    (ai-islands--finish request '(:status cancelled))
    (when-let* ((stop (ai-islands-request-stop request)))
      (setf (ai-islands-request-stop request) nil)
      (funcall stop))))

(provide 'ai-islands)
;;; ai-islands.el ends here
