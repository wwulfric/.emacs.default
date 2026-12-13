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

(cl-defstruct (ai-islands-responses-provider (:include llm-openai))
  base-url)

;; Both chat and embedding requests in llm-openai dispatch through this
;; generic. Inherit its Responses payload and response parser.
(cl-defmethod llm-openai--url ((provider ai-islands-responses-provider) command)
  (concat (ai-islands-responses-provider-base-url provider) "/" command))

(defcustom ai-islands-openai-model nil
  "OpenAI Responses model name.  Nil uses the installed llm provider's default."
  :type '(choice (const :tag "Provider default" nil) string)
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
           (key (or (getenv env) (auth-source-pick-first-password :host host))))
      (unless (and (stringp key) (not (string-blank-p key)))
        (user-error "Set %s or an auth-source password for %s" env host))
      (let ((provider (if ai-islands-openai-model
                          (make-llm-openai :key key :chat-model ai-islands-openai-model)
                        (make-llm-openai :key key))))
        (if (equal base "https://api.openai.com/v1")
            provider
          (make-ai-islands-responses-provider
           :base-url base :key (llm-openai-key provider)
           :chat-model (llm-openai-chat-model provider)))))))

(defun ai-islands-llm-start (profile instruction input output finish)
  "Use PROFILE's provider for one generation with INSTRUCTION and INPUT.
OUTPUT selects text or JSON.  Send the terminal response to FINISH."
  (unless (require 'llm nil t)
    (user-error "Install the GNU ELPA package llm (0.31 or newer)"))
  (let* ((provider (funcall (plist-get profile :provider)))
         (llm-request-plz-timeout (or (plist-get profile :timeout) 60))
         (prompt (llm-make-chat-prompt
                  input :context (if (eq output 'json)
                                     (concat instruction "\nReturn only JSON without Markdown fences.")
                                   instruction)))
         (handle (llm-chat-async
                  provider prompt
                  (lambda (text) (funcall finish (list :status 'ok :text text)))
                  (lambda (_type message)
                    (funcall finish (list :status 'error :message (format "%s" message)))))))
    (lambda () (when handle (llm-cancel-request handle)))))

(provide 'ai-islands-llm)
;;; ai-islands-llm.el ends here
