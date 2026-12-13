;;; ai-palette-tests.el --- Tests for natural-language palette command search -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'vertico)
(require 'palette-islands-search)
(require 'ai-islands-palette)

(defvar ai-islands-profiles)
(defvar ai-islands-task-profiles)

;;;; Test helpers

(defvar ai-palette-test--invoked nil
  "List of (COMMAND . BUFFER) recorded by test dummy commands.")

(defun ai-palette-test-cmd-alpha ()
  "Alpha test command for buffer-local binding verification."
  (interactive)
  (push (cons 'ai-palette-test-cmd-alpha (current-buffer))
        ai-palette-test--invoked))

(defun ai-palette-test-cmd-beta ()
  "测试中文说明命令：执行特殊格式整理."
  (interactive)
  (push (cons 'ai-palette-test-cmd-beta (current-buffer))
        ai-palette-test--invoked))

(defun ai-palette-test-cmd-gamma ()
  "Gamma test command."
  (interactive)
  (push (cons 'ai-palette-test-cmd-gamma (current-buffer))
        ai-palette-test--invoked))

(defun ai-palette-test--parse-json (json-string)
  "Parse JSON-STRING exactly as the AI core contract specifies."
  (json-parse-string json-string :object-type 'alist :array-type 'list
                     :null-object :null :false-object :false))

(defmacro ai-palette-test--with-clean-state (&rest body)
  "Run BODY with isolated AI palette state and clean origin buffer."
  (declare (indent 0))
  `(let ((ai-palette-test--invoked nil)
         (ai-islands-palette--session nil)
         (ai-islands-palette--origin-window nil)
         (ai-islands-palette--origin-buffer nil)
         (ai-islands-palette--handle nil)
         (ai-islands-palette--request-id 0)
         (ai-islands-palette--state 'idle)
         (ai-islands-palette--pending-query nil)
         (ai-islands-palette--searched-query nil)
         (ai-islands-palette--last-input "")
         (ai-islands-palette--catalog nil)
         (ai-islands-palette--candidates nil)
         (ai-islands-palette--result-index nil)
         (ai-islands-palette--auto-search-once nil)
         (ai-islands-palette-history nil)
         (origin-buf (generate-new-buffer " *ai-palette-origin*")))
     (unwind-protect
         (save-window-excursion
           (switch-to-buffer origin-buf)
           ,@body)
       (when (buffer-live-p origin-buf)
         (kill-buffer origin-buf)))))

;;;; 1. Bounded local catalog, real commands, Chinese retrieval & original-window bindings

(ert-deftest ai-palette-catalog-bounded-and-real ()
  "Catalog is bounded, numbered from 1, and contains only real eligible commands."
  (ai-palette-test--with-clean-state
    (let* ((catalog (ai-islands-palette--collect-candidates "split window" origin-buf 25))
           (entries (plist-get catalog :entries))
           (by-id (plist-get catalog :by-id)))
      (should (<= (length entries) 25))
      (should (> (length entries) 0))
      (should (= (hash-table-count by-id) (length entries)))
      (let ((expected-id 0))
        (dolist (entry entries)
          (setq expected-id (1+ expected-id))
          (should (= (plist-get entry :id) expected-id))
          (should (eq (gethash expected-id by-id) entry))
          (let ((cmd (plist-get entry :command)))
            (should (symbolp cmd))
            (should (commandp cmd))
            (should-not (get cmd 'byte-obsolete-info))
            (should-not (string-search "--" (symbol-name cmd)))))))))

(ert-deftest ai-palette-catalog-includes-personal-bindings-without-word-overlap ()
  (ai-palette-test--with-clean-state
    (let* ((ai-islands-palette-preferred-commands-function
            (lambda () '(ai-palette-test-cmd-alpha)))
           (catalog (ai-islands-palette--collect-candidates "我想看这行是谁改的" origin-buf 12)))
      (should (seq-find (lambda (entry) (eq (plist-get entry :command) 'ai-palette-test-cmd-alpha))
                        (plist-get catalog :entries))))))

(ert-deftest ai-palette-catalog-chinese-queries ()
  "Chinese natural-language queries surface the corresponding real Emacs commands."
  (ai-palette-test--with-clean-state
    (let ((cases '(("向右分屏" . split-window-right)
                   ("关闭其他窗口" . delete-other-windows)
                   ("显示行号" . display-line-numbers-mode)
                   ("删除行尾空格" . delete-trailing-whitespace)
                   ("特殊格式整理" . ai-palette-test-cmd-beta))))
      (pcase-dolist (`(,query . ,expected) cases)
        (let* ((catalog (ai-islands-palette--collect-candidates query origin-buf 80))
               (cmds (mapcar (lambda (e) (plist-get e :command))
                             (plist-get catalog :entries))))
          (should (memq expected cmds)))))))

(ert-deftest ai-palette-catalog-respects-origin-buffer-bindings-and-predicate ()
  "Catalog reads valid bindings from the original buffer and respects command predicate."
  (ai-palette-test--with-clean-state
    (let ((other-buf (generate-new-buffer " *ai-palette-other*"))
          (local-map (make-sparse-keymap)))
      (unwind-protect
          (progn
            (define-key local-map (kbd "C-c t") #'ai-palette-test-cmd-alpha)
            (define-key local-map [mouse-2] #'ai-palette-test-cmd-gamma)
            (with-current-buffer origin-buf
              (use-local-map local-map))
            ;; Even while another buffer is current, querying origin-buf finds origin-buf's binding.
            (with-current-buffer other-buf
              (let* ((read-extended-command-predicate
                      (lambda (sym buf)
                        (not (and (eq buf origin-buf)
                                  (eq sym 'ai-palette-test-cmd-beta)))))
                     (catalog (ai-islands-palette--collect-candidates
                               "ai-palette-test-cmd" origin-buf 40))
                     (entries (plist-get catalog :entries))
                     (alpha (seq-find (lambda (e) (eq (plist-get e :command)
                                                      'ai-palette-test-cmd-alpha))
                                      entries))
                     (beta (seq-find (lambda (e) (eq (plist-get e :command)
                                                     'ai-palette-test-cmd-beta))
                                     entries))
                     (gamma (seq-find (lambda (e) (eq (plist-get e :command)
                                                      'ai-palette-test-cmd-gamma))
                                      entries)))
                (should alpha)
                (should (equal (plist-get alpha :key) "C-c t"))
                (should-not beta)
                ;; Mouse-only binding must not be reported as a keyboard shortcut.
                (should gamma)
                (should-not (plist-get gamma :key))
                ;; Current buffer was preserved.
                (should (eq (current-buffer) other-buf)))))
        (kill-buffer other-buf)))))

(ert-deftest ai-palette-passthrough-keeps-candidates-for-chinese-input ()
  "Passthrough completion style never filters out English commands when input is Chinese."
  (ai-palette-test--with-clean-state
    (setq ai-islands-palette--candidates '("split-window-right" "split-window-below"))
    (let* ((meta (completion-metadata "向右分屏" #'ai-islands-palette--table nil))
           (all (completion-all-completions
                 "向右分屏" #'ai-islands-palette--table nil 4 meta))
           (tail (last all)))
      (should (eql (cdr tail) 0))
      (setcdr tail nil)
      (should (equal all '("split-window-right" "split-window-below"))))))

;;;; 2. Strict local ID validation & no arbitrary eval

(ert-deftest ai-palette-validate-response-strict-id-check ()
  "Local validation accepts only real catalog IDs and ignores fabricated names/IDs."
  (ai-palette-test--with-clean-state
    (let* ((by-id (make-hash-table :test #'eql))
           (e1 (list :id 1 :command 'ai-palette-test-cmd-alpha
                     :name "ai-palette-test-cmd-alpha" :key "C-c t" :doc "Alpha doc"))
           (e2 (list :id 2 :command 'split-window-right
                     :name "split-window-right" :key "C-x 3" :doc "Split right")))
      (puthash 1 e1 by-id)
      (puthash 2 e2 by-id)
      (let* ((parsed (ai-palette-test--parse-json
                      (concat
                       "{\"matches\":["
                       "{\"id\":2,\"command\":\"kill-emacs\",\"reason\":\"向右分屏\\n第二行\"},"
                       "{\"id\":999,\"reason\":\"out of range\"},"
                       "{\"id\":0,\"reason\":\"zero\"},"
                       "{\"id\":\"1\",\"reason\":\"string id must fail\"},"
                       "{\"id\":2,\"reason\":\"duplicate id\"},"
                       "{\"id\":1,\"reason\":\"本地测试命令\"}"
                       "]}")))
             (res (ai-islands-palette--validate-response parsed by-id 5))
             (valid (plist-get res :valid)))
        (should-not (plist-get res :invalid-schema))
        (should (= (plist-get res :rejected) 3))
        (should (= (length valid) 2))
        ;; Preserves ranking order and uses ONLY local command symbol from by-id (NOT kill-emacs!).
        (should (eq (plist-get (nth 0 valid) :command) 'split-window-right))
        (should (equal (plist-get (nth 0 valid) :reason) "向右分屏 第二行"))
        (should (eq (plist-get (nth 1 valid) :command) 'ai-palette-test-cmd-alpha))
        (should (equal (plist-get (nth 1 valid) :reason) "本地测试命令"))
        ;; Candidate carries expui icon and footer detail properties.
        (let ((cand (ai-islands-palette--make-candidate (nth 0 valid))))
          (should (equal (get-text-property 0 'palette-islands-icon cand)
                         "general/runAnything"))
          (should (string-search "向右分屏 第二行"
                                 (get-text-property 0 'palette-islands-detail cand))))))))

(ert-deftest ai-palette-validate-response-rejects-invalid-schema ()
  "Malformed JSON values are rejected cleanly without error."
  (let ((by-id (make-hash-table :test #'eql)))
    (dolist (bad (list 42 "not-an-object"
                       (ai-palette-test--parse-json "{\"matches\":\"bad\"}")
                       (ai-palette-test--parse-json "{\"other\":[]}")))
      (let ((res (ai-islands-palette--validate-response bad by-id 5)))
        (should (plist-get res :invalid-schema))
        (should-not (plist-get res :valid))))))

;;;; 3. Explicit trigger, async contract, human RET execution, and layout safety

(ert-deftest ai-palette-explicit-trigger-async-and-human-ret ()
  "Typing does not call AI; explicit RET searches asynchronously; second RET runs real command."
  (ai-palette-test--with-clean-state
    (let ((calls nil)
          (cancelled nil)
          (eval-called nil)
          (layout-writes nil)
          (pending-cb nil)
          (pending-catalog-id nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args)
                   (push args calls)
                   (setq pending-cb (plist-get args :on-finish))
                   ;; Find the numeric id assigned to `ai-palette-test-cmd-alpha' in :input.
                   (let ((input (plist-get args :input)))
                     (when (string-match "^\\([0-9]+\\) | ai-palette-test-cmd-alpha |" input)
                       (setq pending-catalog-id (string-to-number (match-string 1 input)))))
                   'handle-1))
                ((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled)))
                ((symbol-function 'eval)
                 (lambda (&rest _) (setq eval-called t)))
                ((symbol-function 'window-resize)
                 (lambda (&rest args) (push (cons 'window-resize args) layout-writes)))
                ((symbol-function 'set-window-fringes)
                 (lambda (&rest args) (push (cons 'set-window-fringes args) layout-writes)))
                ((symbol-function 'set-window-margins)
                 (lambda (&rest args) (push (cons 'set-window-margins args) layout-writes))))
        (let ((cmd-key "C-c a"))
          (keymap-local-set cmd-key #'ai-islands-palette-search)
          ;; Drive the real minibuffer interactively:
          ;; 1) Open palette, type query -> NO AI call yet (explicit trigger).
          ;; 2) Press RET -> triggers AI call once; minibuffer stays open, command not run.
          ;; 3) Simulate async callback arriving -> populates candidates, still not run.
          ;; 4) Press RET again -> exits minibuffer and invokes real command in origin-buf.
          (let ((stage-checks nil))
            (keymap-set ai-islands-palette-minibuffer-map
                        "C-c 1"
                        (lambda ()
                          (interactive)
                          ;; After typing, before first RET:
                          (push (list :before-ret (length calls)) stage-checks)))
            (keymap-set ai-islands-palette-minibuffer-map
                        "C-c 2"
                        (lambda ()
                          (interactive)
                          ;; After first RET, while minibuffer is still open:
                          (push (list :after-first-ret (length calls)
                                      :state ai-islands-palette--state
                                      :invoked-so-far (length ai-palette-test--invoked))
                                stage-checks)
                          (should pending-cb)
                          (should pending-catalog-id)
                          (funcall pending-cb
                                   (list :status 'ok
                                         :value (ai-palette-test--parse-json
                                                 (format "{\"matches\":[{\"id\":%d,\"reason\":\"运行测试命令\"}]}"
                                                         pending-catalog-id))))
                          ;; Even after on-finish, command MUST NOT be invoked automatically!
                          (push (list :after-callback
                                      :state ai-islands-palette--state
                                      :candidates (copy-sequence ai-islands-palette--candidates)
                                      :invoked-so-far (length ai-palette-test--invoked))
                                stage-checks)))
            (unwind-protect
                (execute-kbd-macro
                 (vconcat (kbd cmd-key)
                          "ai-palette-test-cmd-alpha"
                          (kbd "C-c 1")
                          (kbd "RET")
                          (kbd "C-c 2")
                          (kbd "RET")))
              (keymap-unset ai-islands-palette-minibuffer-map "C-c 1" t)
              (keymap-unset ai-islands-palette-minibuffer-map "C-c 2" t))
            (setq stage-checks (nreverse stage-checks))
            ;; 1. Zero calls before explicit RET.
            (should (equal (nth 0 stage-checks) '(:before-ret 0)))
            ;; 2. Exactly one call after first RET; state is searching; nothing invoked.
            (should (equal (nth 1 stage-checks)
                           '(:after-first-ret 1 :state searching :invoked-so-far 0)))
            ;; 3. After async callback: ready, candidate populated, still NOT auto-executed.
            (should (equal (nth 2 stage-checks)
                           '(:after-callback :state ready
                             :candidates ("ai-palette-test-cmd-alpha")
                             :invoked-so-far 0)))
            ;; 4. Contract arguments verified.
            (should (= (length calls) 1))
            (let ((call (car calls)))
              (should (eq (plist-get call :task) 'palette-command-search))
              (should (eq (plist-get call :output) 'json))
              (should (stringp (plist-get call :instruction)))
              (should (string-search "Query: ai-palette-test-cmd-alpha"
                                     (plist-get call :input)))
              (should (functionp (plist-get call :on-finish))))
            ;; 5. Human RET invoked the real command in origin-buf, no eval, no layout writes.
            (should (equal ai-palette-test--invoked
                           (list (cons 'ai-palette-test-cmd-alpha origin-buf))))
            (should (eq (current-buffer) origin-buf))
            (should-not eval-called)
            (should-not layout-writes)))))))

;;;; 4. Cancellation on C-g, close/switch, re-entry, and late callback safety

(ert-deftest ai-palette-cancel-on-quit-and-ignore-late-callback ()
  "C-g cancels the active handle, keeps origin buffer, and ignores late callbacks."
  (ai-palette-test--with-clean-state
    (let ((cancelled nil)
          (late-cb nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args)
                   (setq late-cb (plist-get args :on-finish))
                   'handle-quit))
                ((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled))))
        (keymap-local-set "C-c q" #'ai-islands-palette-search)
        (ignore-errors
          (execute-kbd-macro (vconcat (kbd "C-c q") "向右分屏" (kbd "RET") (kbd "C-g"))))
        (should (equal cancelled '(handle-quit)))
        (should (eq (current-buffer) origin-buf))
        (should-not ai-islands-palette--handle)
        (should-not ai-islands-palette--session)
        ;; Late async callback after C-g must be a complete no-op.
        (should late-cb)
        (funcall late-cb (list :status 'ok
                               :value (ai-palette-test--parse-json
                                       "{\"matches\":[{\"id\":1,\"reason\":\"late\"}]}")))
        (funcall late-cb (list :status 'cancelled))
        (should-not ai-islands-palette--candidates)
        (should-not ai-palette-test--invoked)
        (should (eq (current-buffer) origin-buf))))))

(ert-deftest ai-palette-cancel-on-retrigger-and-stale-callback ()
  "Re-triggering search cancels the previous handle and ignores its late reply."
  (ai-palette-test--with-clean-state
    (let ((handles '(h1 h2))
          (callbacks nil)
          (cancelled nil)
          (final-state nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args)
                   (let ((h (pop handles)))
                     (push (cons h (plist-get args :on-finish)) callbacks)
                     h)))
                ((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled))))
        (keymap-local-set "C-c r" #'ai-islands-palette-search)
        (keymap-set ai-islands-palette-minibuffer-map
                    "C-c 3"
                    (lambda ()
                      (interactive)
                      ;; Trigger #1 is in flight (h1); edit input and trigger #2 (h2).
                      (should (eq ai-islands-palette--handle 'h1))
                      (delete-minibuffer-contents)
                      (insert "ai-palette-test-cmd-beta")
                      (ai-islands-palette-confirm-or-search)
                      ;; h1 must be cancelled and h2 active.
                      (should (equal cancelled '(h1)))
                      (should (eq ai-islands-palette--handle 'h2))
                      ;; Deliver stale callback for h1 -> must be ignored!
                      (funcall (alist-get 'h1 callbacks)
                               (list :status 'ok
                                     :value (ai-palette-test--parse-json
                                             "{\"matches\":[{\"id\":1,\"reason\":\"stale\"}]}")))
                      (should (eq ai-islands-palette--state 'searching))
                      (should-not ai-islands-palette--candidates)
                      ;; Deliver error for h2 -> updates cleanly to error state.
                      (funcall (alist-get 'h2 callbacks)
                               (list :status 'error :message "rate limited"))
                      (setq final-state ai-islands-palette--state)))
        (unwind-protect
            (ignore-errors
              (execute-kbd-macro
               (vconcat (kbd "C-c r") "向右分屏" (kbd "RET") (kbd "C-c 3") (kbd "C-g"))))
          (keymap-unset ai-islands-palette-minibuffer-map "C-c 3" t))
        (should (eq final-state 'error))
        ;; h1 was cancelled on re-trigger; h2 finished with error so not double-cancelled.
        (should (equal cancelled '(h1)))
        (should (eq (current-buffer) origin-buf))))))

(ert-deftest ai-palette-cancel-on-reentry-command ()
  "Re-entering `ai-islands-palette-search' cancels any prior in-flight handle."
  (ai-palette-test--with-clean-state
    (let ((cancelled nil))
      (cl-letf (((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled))))
        (setq ai-islands-palette--handle 'stale-handle)
        (keymap-local-set "C-c e" #'ai-islands-palette-search)
        (ignore-errors
          (execute-kbd-macro (vconcat (kbd "C-c e") (kbd "C-g"))))
        (should (equal cancelled '(stale-handle)))
        (should (eq (current-buffer) origin-buf))))))

;;;; 5. Integration with `palette-islands-search' (? kind) and switch-from-commands

(ert-deftest ai-palette-switch-from-commands-carries-input ()
  "Switching from Commands carries typed Chinese input into registered `?` AI kind."
  (ai-palette-test--with-clean-state
    (let* ((palette-islands-search-kinds
            '((files nil "Files" project-find-file)
              (commands ">" "Commands" execute-extended-command)
              (ai "?" "AI" ai-islands-palette-search)))
           (ai-islands-palette-trigger-on-switch t)
           (calls nil)
           (cancelled nil)
           (observed-input nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args)
                   (push args calls)
                   (setq observed-input (minibuffer-contents-no-properties))
                   'handle-switched))
                ((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled))))
        (keymap-set palette-islands-search-map "M-?" #'ai-islands-palette-switch-from-commands)
        (keymap-local-set "C-c s" #'palette-islands-search-commands)
        (unwind-protect
            (ignore-errors
              (execute-kbd-macro
               (vconcat (kbd "C-c s") "向右分屏" (kbd "M-?") (kbd "C-g"))))
          (keymap-unset palette-islands-search-map "M-?" t))
        ;; Switched into AI kind carrying "向右分屏", explicitly triggered once, then C-g cancelled.
        (should (equal observed-input "向右分屏"))
        (should (= (length calls) 1))
        (should (string-search "Query: 向右分屏" (plist-get (car calls) :input)))
        (should (equal cancelled '(handle-switched)))
        (should (eq (current-buffer) origin-buf))))))

(ert-deftest ai-palette-switch-from-commands-empty-does-not-trigger ()
  "Switching from Commands with empty input does not start an AI request."
  (ai-palette-test--with-clean-state
    (let* ((palette-islands-search-kinds
            '((files nil "Files" project-find-file)
              (commands ">" "Commands" execute-extended-command)
              (ai "?" "AI" ai-islands-palette-search)))
           (ai-islands-palette-trigger-on-switch t)
           (calls nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args) (push args calls) 'h)))
        (keymap-set palette-islands-search-map "M-?" #'ai-islands-palette-switch-from-commands)
        (keymap-local-set "C-c s" #'palette-islands-search-commands)
        (unwind-protect
            (ignore-errors
              (execute-kbd-macro (vconcat (kbd "C-c s") (kbd "M-?") (kbd "C-g"))))
          (keymap-unset palette-islands-search-map "M-?" t))
        (should-not calls)
        (should (eq (current-buffer) origin-buf))))))

(ert-deftest ai-palette-search-kind-prefix-and-cancel-on-switch-out ()
  "Typing `?` switches to AI search, and pressing DEL / switching kind cancels in-flight request."
  (ai-palette-test--with-clean-state
    (let* ((palette-islands-search-kinds
            '((files nil "Files" ignore)
              (commands ">" "Commands" execute-extended-command)
              (ai "?" "AI" ai-islands-palette-search)))
           (cancelled nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest _args) 'handle-tab-switch))
                ((symbol-function 'ai-islands-cancel)
                 (lambda (h) (push h cancelled))))
        (keymap-local-set "C-c p" (lambda () (interactive)
                                    (palette-islands-search-run 'ai nil)))
        (keymap-set ai-islands-palette-minibuffer-map
                    "C-c 4"
                    (lambda ()
                      (interactive)
                      (palette-islands-search--switch 'commands nil)))
        (unwind-protect
            (ignore-errors
              (execute-kbd-macro
               (vconcat (kbd "C-c p") "显示行号" (kbd "RET") (kbd "C-c 4") (kbd "C-g"))))
          (keymap-unset ai-islands-palette-minibuffer-map "C-c 4" t))
        (should (equal cancelled '(handle-tab-switch)))
        (should (eq (current-buffer) origin-buf))))))

;;;; 6. Vertico navigation, annotations, and switch-without-auto-trigger

(ert-deftest ai-palette-vertico-select-second-candidate ()
  "With Vertico enabled, navigating to the 2nd AI match and pressing RET runs that command."
  (ai-palette-test--with-clean-state
    (let ((pending-cb nil)
          (id-alpha nil)
          (id-beta nil)
          (layout-writes nil)
          (was-vertico vertico-mode))
      (unwind-protect
          (progn
            (vertico-mode 1)
            (let ((record-layout
                   (lambda (fn)
                     (lambda (&rest args)
                       (let ((win (or (car args) (selected-window))))
                         (unless (window-minibuffer-p win)
                           (push (cons fn args) layout-writes)))))))
              (let ((rec-resize (funcall record-layout 'window-resize))
                    (rec-fringe (funcall record-layout 'set-window-fringes))
                    (rec-margin (funcall record-layout 'set-window-margins)))
                (advice-add 'window-resize :before rec-resize)
                (advice-add 'set-window-fringes :before rec-fringe)
                (advice-add 'set-window-margins :before rec-margin)
                (unwind-protect
                    (cl-letf (((symbol-function 'ai-islands-generate)
                               (lambda (&rest args)
                                 (setq pending-cb (plist-get args :on-finish))
                                 (let ((input (plist-get args :input)))
                                   (when (string-match "^\\([0-9]+\\) | ai-palette-test-cmd-alpha |" input)
                                     (setq id-alpha (string-to-number (match-string 1 input))))
                                   (when (string-match "^\\([0-9]+\\) | ai-palette-test-cmd-beta |" input)
                                     (setq id-beta (string-to-number (match-string 1 input)))))
                                 'h-vertico))
                              ((symbol-function 'ai-islands-cancel) #'ignore))
                      (keymap-local-set "C-c v" #'ai-islands-palette-search)
                      (keymap-set ai-islands-palette-minibuffer-map
                                  "C-c 5"
                                  (lambda ()
                                    (interactive)
                                    (should id-alpha)
                                    (should id-beta)
                                    (funcall pending-cb
                                             (list :status 'ok
                                                   :value (ai-palette-test--parse-json
                                                           (format "{\"matches\":[{\"id\":%d,\"reason\":\"第一个\"},{\"id\":%d,\"reason\":\"第二个\"}]}"
                                                                   id-alpha id-beta))))))
                      (unwind-protect
                          (execute-kbd-macro
                           (vconcat (kbd "C-c v")
                                    "ai-palette-test-cmd"
                                    (kbd "RET")
                                    (kbd "C-c 5")
                                    (kbd "C-n")
                                    (kbd "RET")))
                        (keymap-unset ai-islands-palette-minibuffer-map "C-c 5" t))
                      (should (equal ai-palette-test--invoked
                                     (list (cons 'ai-palette-test-cmd-beta origin-buf))))
                      (should (eq (current-buffer) origin-buf))
                      (should-not layout-writes))
                  (advice-remove 'window-resize rec-resize)
                  (advice-remove 'set-window-fringes rec-fringe)
                  (advice-remove 'set-window-margins rec-margin)))))
        (unless was-vertico
          (vertico-mode -1))))))

(ert-deftest ai-palette-annotation-includes-reason-and-origin-key ()
  "Annotations display both the AI reason and the verified original-window binding."
  (ai-palette-test--with-clean-state
    (let ((index (make-hash-table :test #'equal))
          (entry (list :id 1
                       :command 'ai-palette-test-cmd-alpha
                       :name "ai-palette-test-cmd-alpha"
                       :key "C-c t"
                       :key-vector (kbd "C-c t")
                       :doc "Alpha doc"
                       :reason "执行本地测试命令")))
      (puthash "ai-palette-test-cmd-alpha" entry index)
      (setq ai-islands-palette--result-index index)
      (let* ((cand (ai-islands-palette--make-candidate entry))
             (ann (ai-islands-palette--annotate cand)))
        (should (string-search "执行本地测试命令" ann))
        (should (string-search "C-c t" ann))
        (should (equal (palette-islands-candidate-detail cand)
                       "执行本地测试命令 · Alpha doc"))))))

(ert-deftest ai-palette-switch-without-auto-trigger-waits-for-ret ()
  "When `ai-islands-palette-trigger-on-switch' is nil, switching pre-fills input without calling AI."
  (ai-palette-test--with-clean-state
    (let* ((palette-islands-search-kinds
            '((files nil "Files" project-find-file)
              (commands ">" "Commands" execute-extended-command)
              (ai "?" "AI" ai-islands-palette-search)))
           (ai-islands-palette-trigger-on-switch nil)
           (calls nil)
           (seen-input nil))
      (cl-letf (((symbol-function 'ai-islands-generate)
                 (lambda (&rest args) (push args calls) 'h)))
        (keymap-set palette-islands-search-map "M-?" #'ai-islands-palette-switch-from-commands)
        (keymap-set ai-islands-palette-minibuffer-map
                    "C-c 6"
                    (lambda ()
                      (interactive)
                      (setq seen-input (minibuffer-contents-no-properties))))
        (keymap-local-set "C-c s" #'palette-islands-search-commands)
        (unwind-protect
            (ignore-errors
              (execute-kbd-macro
               (vconcat (kbd "C-c s") "显示行号" (kbd "M-?") (kbd "C-c 6") (kbd "C-g"))))
          (keymap-unset palette-islands-search-map "M-?" t)
          (keymap-unset ai-islands-palette-minibuffer-map "C-c 6" t))
        (should (equal seen-input "显示行号"))
        (should-not calls)
        (should (eq (current-buffer) origin-buf))))))

(ert-deftest ai-palette-validate-response-handles-json-nulls ()
  "JSON null values for reason or matches are handled cleanly."
  (let ((by-id (make-hash-table :test #'eql)))
    (puthash 1 (list :id 1 :command 'ai-palette-test-cmd-alpha
                     :name "ai-palette-test-cmd-alpha" :key nil :doc "Alpha doc")
             by-id)
    (let* ((res1 (ai-islands-palette--validate-response
                  (ai-palette-test--parse-json "{\"matches\":[{\"id\":1,\"reason\":null}]}")
                  by-id 5))
           (res2 (ai-islands-palette--validate-response
                  (ai-palette-test--parse-json "{\"matches\":null}")
                  by-id 5)))
      (should-not (plist-get res1 :invalid-schema))
      (should (= (length (plist-get res1 :valid)) 1))
      (should-not (plist-get (car (plist-get res1 :valid)) :reason))
      (should-not (plist-get res2 :invalid-schema))
      (should-not (plist-get res2 :valid)))))

(ert-deftest ai-palette-integrates-with-ai-islands-core ()
  "End-to-end check against real `ai-islands-generate' and `ai-islands-cancel' when present."
  (skip-unless (require 'ai-islands nil t))
  (ai-palette-test--with-clean-state
    (let* ((stopped nil)
           (ai-islands-task-profiles nil)
           (ai-islands-profiles
           `((default :start
                      ,(lambda (_profile _instruction input output finish)
                         (should (eq output 'json))
                         (let ((id (and (string-match "^\\([0-9]+\\) | ai-palette-test-cmd-alpha |" input)
                                        (string-to-number (match-string 1 input)))))
                           (should id)
                           (funcall finish
                                    (list :status 'ok
                                          :text (format "{\"matches\":[{\"id\":%d,\"reason\":\"通过核心返回\"}]}" id))))
                         (lambda () (setq stopped t)))))))
      (keymap-local-set "C-c i" #'ai-islands-palette-search)
      (keymap-set ai-islands-palette-minibuffer-map
                  "C-c 7"
                  (lambda ()
                    (interactive)
                    ;; Drain the 0-second dispatch timer queued by `ai-islands--finish'.
                    (sit-for 0.05)
                    (should (eq ai-islands-palette--state 'ready))
                    (should (equal ai-islands-palette--candidates
                                   '("ai-palette-test-cmd-alpha")))))
      (unwind-protect
          (execute-kbd-macro
           (vconcat (kbd "C-c i")
                    "ai-palette-test-cmd-alpha"
                    (kbd "RET")
                    (kbd "C-c 7")
                    (kbd "RET")))
        (keymap-unset ai-islands-palette-minibuffer-map "C-c 7" t))
      (should (equal ai-palette-test--invoked
                     (list (cons 'ai-palette-test-cmd-alpha origin-buf))))
      (should-not stopped)
      (should (eq (current-buffer) origin-buf)))))

(provide 'ai-palette-tests)
;;; ai-palette-tests.el ends here
