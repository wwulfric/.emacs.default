;;; ai-islands-llm.el --- Generate with an Emacs llm provider -*- lexical-binding: t; -*-

;;; Code:
(require 'ai-islands)
(require 'auth-source)
(require 'llm-openai)
(require 'url-parse)
(declare-function llm-chat-async "llm")
(declare-function llm-make-chat-prompt "llm")
(declare-function llm-cancel-request "llm")
(defvar llm-request-plz-timeout)

(defcustom ai-islands-openai-base-url "https://api.openai.com/v1"
  "Base URL of the Responses API, including its version or gateway path."
  :type 'string
  :group 'ai-islands)

(defcustom ai-islands-openai-token-reference nil
  "1Password secret reference for the configured Responses endpoint.
When set, each generation reads this field with the local op CLI.
Nil uses the environment or auth-source."
  :type '(choice (const :tag "Environment or auth-source" nil) string)
  :group 'ai-islands)

(cl-defstruct (ai-islands-responses-provider (:include llm-openai))
  base-url token-reference)

;; Both chat and embedding requests in llm-openai dispatch through this
;; generic. Inherit its Responses payload and response parser.
(cl-defmethod llm-openai--url ((provider ai-islands-responses-provider) command)
  (concat (ai-islands-responses-provider-base-url provider) "/" command))

(defcustom ai-islands-openai-model nil
  "OpenAI Responses model name.  Nil uses the installed llm provider's default."
  :type '(choice (const :tag "Provider default" nil) string)
  :group 'ai-islands)

(defcustom ai-islands-openai-reasoning-effort nil
  "Explicit reasoning.effort sent to the configured Responses endpoint."
  :type '(choice (const :tag "Model default" nil) string)
  :group 'ai-islands)

(defun ai-islands-openai-provider ()
  "Make a Responses provider for the configured endpoint and model."
  (let* ((base (string-trim-right (string-trim ai-islands-openai-base-url) "/+"))
         (url (url-generic-parse-url base))
         (host (url-host url)))
    (unless (and (member (url-type url) '("http" "https"))
                 (stringp host) (not (string-empty-p host))
                 (not (url-user url)) (not (string-match-p "[?#]" base)))
      (user-error "Set ai-islands-openai-base-url to an HTTP(S) API base URL"))
    (let* ((official (and (equal host "api.openai.com") (equal (url-type url) "https")
                          (= (url-port url) 443)))
           (env (if official "OPENAI_API_KEY" "AI_ISLANDS_API_KEY"))
           (reference ai-islands-openai-token-reference)
           (key (unless reference
                  (or (getenv env) (auth-source-pick-first-password :host host)))))
      (when (and reference (not (and (stringp reference) (string-prefix-p "op://" reference))))
        (user-error "Set ai-islands-openai-token-reference to an op:// field reference"))
      (unless (or reference (and (stringp key) (not (string-blank-p key))))
        (user-error "Set %s or an auth-source password for %s" env host))
      (let ((provider (if ai-islands-openai-model
                          (make-llm-openai :key key :chat-model ai-islands-openai-model)
                        (make-llm-openai :key key))))
        (when (or reference (not (equal base "https://api.openai.com/v1")))
          (setq provider
                (make-ai-islands-responses-provider
                 :base-url base :token-reference reference :key (llm-openai-key provider)
                 :chat-model (llm-openai-chat-model provider))))
        ;; Forward an explicit effort even for models newer than llm's catalog.
        (when ai-islands-openai-reasoning-effort
          (setf (llm-standard-chat-provider-default-chat-non-standard-params provider)
                `((reasoning . ((effort . ,ai-islands-openai-reasoning-effort))))))
        provider))))

(defun ai-islands-llm--read-token (reference start finish)
  "Read REFERENCE asynchronously, then call START with the token.
START returns the model request's cancel function.  Report lookup failures
to FINISH.  Return a cancel function that works during either stage."
  (let* ((default-directory "/") ; Always use the local CLI, even from TRAMP.
         (op (or (executable-find "op") (user-error "1Password CLI (op) was not found")))
         (stderr (make-pipe-process :name "ai-islands-op-stderr" :noquery t :filter #'ignore))
         (token "") process cancel-model cancelled)
    (unwind-protect
        (setq process
              (make-process
               :name "ai-islands-op" :buffer nil :connection-type 'pipe :noquery t
               :command (list op "read" "--no-newline" reference)
               :coding 'utf-8-unix :stderr stderr
               :filter (lambda (_ chunk) (unless cancelled (setq token (concat token chunk))))
               :sentinel
               (lambda (proc _event)
                 (when (memq (process-status proc) '(exit signal))
                   (when (process-live-p stderr) (delete-process stderr))
                   (unwind-protect
                       (unless cancelled
                         (if (and (eq (process-status proc) 'exit)
                                  (zerop (process-exit-status proc))
                                  (not (string-blank-p token))
                                  (not (string-match-p "[\r\n]" token)))
                             (condition-case err
                                 (setq cancel-model (funcall start token))
                               (error (funcall finish (list :status 'error :message
                                                            (error-message-string err)))))
                           (funcall finish '(:status error :message
                                            "1Password could not read the token. Check the field reference and CLI authorization."))))
                     (setq token nil))))))
      (unless process (when (process-live-p stderr) (delete-process stderr))))
    (lambda ()
      (setq cancelled t token nil)
      (when (process-live-p process) (delete-process process))
      (when cancel-model (funcall cancel-model)))))

(defun ai-islands-llm-start (profile instruction input output finish)
  "Use PROFILE's provider for one generation with INSTRUCTION and INPUT.
OUTPUT selects text or JSON.  Send the terminal response to FINISH."
  (let* ((provider (funcall (plist-get profile :provider)))
         (reference (and (ai-islands-responses-provider-p provider)
                         (ai-islands-responses-provider-token-reference provider)))
         (prompt (llm-make-chat-prompt
                  input :context (if (eq output 'json)
                                     (concat instruction "\nReturn only JSON without Markdown fences.")
                                   instruction))))
    (cl-labels ((send-request ()
                  (let* ((llm-request-plz-timeout (or (plist-get profile :timeout) 60))
                         (handle (llm-chat-async
                                  provider prompt
                                  (lambda (text) (funcall finish (list :status 'ok :text text)))
                                  (lambda (_type message)
                                    (funcall finish (list :status 'error :message (format "%s" message)))))))
                    (lambda () (when handle (llm-cancel-request handle))))))
      (if reference
          (ai-islands-llm--read-token
           reference
           (lambda (token)
             (setf (llm-openai-key provider) (llm-openai-key (make-llm-openai :key token)))
             (send-request))
           finish)
        (send-request)))))

(provide 'ai-islands-llm)
;;; ai-islands-llm.el ends here
