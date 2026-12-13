;;; ai-islands-palette.el --- Natural-language command search for the palette -*- lexical-binding: t; -*-

;;; Commentary:
;; Natural-language command search for the floating palette (`palette-islands').
;;
;; Entrypoints:
;; - `ai-islands-palette-search': interactive picker that works both standalone
;;   and as the `?' kind in `palette-islands-search-kinds'.
;; - `ai-islands-palette-switch-from-commands': switches from the Commands
;;   picker (`>' / `execute-extended-command') into AI search carrying the
;;   current minibuffer input.
;;
;; Design invariants:
;; - Explicit trigger only: typing in the minibuffer never starts an AI call.
;;   Press RET (or C-RET / C-c C-c) to search; once results match the current
;;   input, RET invokes the selected real local command via
;;   `command-execute'.
;; - Bounded, real local catalog: candidates are collected from real commands
;;   applicable to the pre-invocation buffer, with bindings verified against
;;   that buffer's active keymaps, capped at `ai-islands-palette-max-candidates'.
;; - Strict local validation: every candidate sent to the model carries a
;;   sequential integer id; model output is validated locally by id only,
;;   never executing arbitrary code or trusting model-fabricated command names.
;; - Async & cancellable: `C-g', closing the minibuffer, switching kinds, or
;;   re-entering cancels the active handle via `ai-islands-cancel' and ignores
;;   late callbacks.
;; - Layout-safe: content updates only refresh minibuffer status/candidates
;;   and never resize or alter editor windows, fringes or margins.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(declare-function ai-islands-generate "ai-islands" (&rest args))
(declare-function ai-islands-cancel "ai-islands" (request))
(declare-function my/completion-keys "init-completion" (key))
(declare-function palette-islands-active-placement "palette-islands" ())
(declare-function palette-islands-candidates-text-end "palette-islands-candidates" ())
(declare-function palette-islands-draw-right-space "palette-islands-draw" (text &optional edge buffer))
(declare-function palette-islands-search--switch "palette-islands-search" (kind input))
(declare-function palette-islands-search--typed "palette-islands-search" ())
(declare-function palette-islands-set-action "palette-islands" (key description))
(declare-function palette-islands-set-status "palette-islands" (status))
(declare-function palette-islands-text-width "palette-islands" ())
(declare-function vertico--candidate "vertico" (&optional hl))
(declare-function vertico--exhibit "vertico" ())

(defvar palette-islands-annotation-height)
(defvar palette-islands-search--current)
(defvar palette-islands-search-kinds)
(defvar palette-islands-titles)
(defvar vertico--index)
(defvar vertico--input)
(defvar vertico--lock-candidate)
(defvar vertico-mode)

;;;; Customization

(defgroup ai-islands-palette nil
  "Natural-language command search for the floating palette."
  :group 'minibuffer
  :prefix "ai-islands-palette-")

(defcustom ai-islands-palette-max-candidates 120
  "Maximum number of local commands sent to the AI model per search."
  :type 'natnum
  :group 'ai-islands-palette)

(defcustom ai-islands-palette-preferred-commands-function nil
  "Optional function listing commands configured for the current buffer.
These get space in the catalog even when a description uses different words
from the command name and documentation."
  :type '(choice (const nil) function)
  :group 'ai-islands-palette)

(defcustom ai-islands-palette-max-results 10
  "Maximum number of validated commands displayed in the palette."
  :type 'natnum
  :group 'ai-islands-palette)

(defcustom ai-islands-palette-trigger-on-switch t
  "When non-nil, `ai-islands-palette-switch-from-commands' triggers a search.
Only applies when switching with non-empty input; empty input always waits
for an explicit trigger."
  :type 'boolean
  :group 'ai-islands-palette)

(defcustom ai-islands-palette-command-icon "general/runAnything"
  "Bundled expui icon name shown for matched commands in the palette."
  :type '(choice (const nil) string)
  :group 'ai-islands-palette)

(with-eval-after-load 'palette-islands-env
  (add-to-list 'palette-islands-titles '(ai-islands-palette-search . "AI Commands")))

;;;; Bilingual concept expansion & catalog heuristics

(defconst ai-islands-palette--zh-synonyms
  '(("分屏" "split" "window")
    ("窗口" "window" "other-window" "delete-window" "balance-windows")
    ("右" "right" "forward" "horizontally")
    ("左" "left" "backward")
    ("上" "up" "above" "previous")
    ("下" "down" "below" "next" "vertically")
    ("水平" "below" "vertically" "horizontal")
    ("垂直" "right" "horizontally" "vertical")
    ("全屏" "fullscreen" "maximize" "frame")
    ("最大化" "maximize" "delete-other-windows")
    ("均衡" "balance-windows" "balance")
    ("行号" "line-numbers" "display-line-numbers" "linum")
    ("换行" "truncate" "visual-line" "wrap" "fill")
    ("折行" "truncate" "visual-line" "wrap")
    ("截断" "truncate" "toggle-truncate-lines")
    ("注释" "comment" "uncomment")
    ("格式化" "format" "indent" "pretty")
    ("缩进" "indent" "tabify" "untabify")
    ("对齐" "align")
    ("重命名" "rename")
    ("引用" "references" "reference" "xref")
    ("定义" "definitions" "definition" "find-def" "xref")
    ("实现" "implementation" "implementations" "xref")
    ("跳转" "goto" "jump" "find" "xref" "imenu")
    ("返回" "go-back" "back" "pop")
    ("前进" "go-forward" "forward")
    ("搜索" "search" "ripgrep" "grep" "find" "occur" "isearch" "consult")
    ("查找" "find" "search" "grep" "ripgrep" "occur" "isearch")
    ("全局" "ripgrep" "project" "workspace" "grep")
    ("替换" "replace" "query-replace")
    ("撤销" "undo")
    ("重做" "redo" "undo-redo")
    ("保存" "save" "write")
    ("打开" "find-file" "open" "visit" "show")
    ("关闭" "close" "kill" "delete" "quit")
    ("删除" "delete" "kill" "remove" "clear")
    ("新建" "new" "create" "make")
    ("复制" "copy" "kill-ring-save" "duplicate")
    ("粘贴" "yank" "paste")
    ("剪切" "kill" "cut")
    ("清空" "erase" "clear" "delete")
    ("文件" "file" "find-file" "save" "project-find-file" "revert")
    ("目录" "dired" "directory" "folder" "sidebar")
    ("侧边栏" "sidebar" "dired" "tree")
    ("项目" "project" "workspace")
    ("工作区" "workspace" "project")
    ("缓冲区" "buffer" "ibuffer" "switch-to-buffer" "kill-buffer")
    ("标签" "tab" "tab-line" "tab-bar")
    ("页签" "tab" "tab-line")
    ("最近" "recent" "locations" "consult-buffer")
    ("历史" "history" "recent" "locations" "log")
    ("刷新" "revert" "refresh" "reload")
    ("重载" "revert" "reload" "load")
    ("只读" "read-only")
    ("折叠" "hide" "fold" "hs-" "outline")
    ("展开" "show" "unfold" "hs-" "outline")
    ("大纲" "imenu" "structure" "outline" "symbol")
    ("符号" "symbol" "imenu" "workspace-symbol")
    ("行" "line" "goto-line" "kill-line" "duplicate-line" "hl-line")
    ("排序" "sort" "sort-lines")
    ("去重" "duplicate" "delete-duplicate-lines")
    ("重复" "duplicate" "delete-duplicate-lines")
    ("空格" "whitespace" "trailing" "delete-trailing-whitespace" "tabify" "untabify")
    ("空白" "whitespace" "trailing" "blank")
    ("大小写" "upcase" "downcase" "capitalize" "case")
    ("大写" "upcase" "capitalize")
    ("小写" "downcase")
    ("编码" "coding" "encoding" "revert-buffer-with-coding-system")
    ("主题" "theme" "load-theme" "customize-themes")
    ("字体" "font" "text-scale" "scale")
    ("放大" "increase" "text-scale-increase" "enlarge" "zoom")
    ("缩小" "decrease" "text-scale-decrease" "shrink")
    ("高亮" "highlight" "hl-line")
    ("居中" "recenter" "center")
    ("光标" "cursor" "caret" "multiple-cursors" "mc/")
    ("多光标" "multiple-cursors" "caret" "mc/")
    ("选区" "region" "selection" "mark" "extend" "expand")
    ("选中" "mark" "region" "selection" "extend")
    ("矩形" "rectangle" "string-rectangle" "kill-rectangle")
    ("宏" "kmacro" "macro")
    ("书签" "bookmark")
    ("寄存器" "register")
    ("终端" "shell" "eshell" "term" "ansi-term" "vterm")
    ("命令行" "shell" "eshell" "compile" "async-shell-command")
    ("编译" "compile" "recompile" "byte-compile")
    ("执行" "eval" "execute" "run" "compile")
    ("求值" "eval" "eval-buffer" "eval-region" "eval-last-sexp")
    ("诊断" "problems" "diagnostic" "flymake" "error")
    ("错误" "problems" "error" "flymake" "next-error")
    ("提交" "commit" "git-islands-commit" "magit")
    ("分支" "branch" "git-islands" "magit")
    ("日志" "log" "git-islands-log" "messages")
    ("差异" "diff" "ediff" "hunk" "diff-hl")
    ("比较" "diff" "ediff" "compare")
    ("对比" "diff" "ediff" "compare")
    ("追溯" "annotate" "blame" "git-islands-annotate")
    ("作者" "annotate" "blame")
    ("拉取" "pull" "fetch" "git")
    ("推送" "push" "git")
    ("暂存" "stage" "stash" "git")
    ("冲突" "conflict" "merge" "smerge")
    ("合并" "merge" "conflict")
    ("快捷键" "keys" "describe-key" "where-is" "binding")
    ("帮助" "describe" "help" "apropos" "info")
    ("文档" "describe" "documentation" "info" "man")
    ("函数" "describe-function" "function" "defun")
    ("变量" "describe-variable" "variable" "customize")
    ("设置" "customize" "config" "options")
    ("配置" "customize" "config" "init")
    ("包" "package" "list-packages")
    ("字数" "count-words" "count")
    ("统计" "count-words" "count")
    ("拼写" "ispell" "flyspell" "spell")
    ("切换" "toggle" "switch" "cycle" "mode")
    ("显示" "display" "show" "toggle" "mode")
    ("隐藏" "hide" "toggle"))
  "Chinese query terms mapped to English command/docstring keywords.")

(defconst ai-islands-palette--common-commands
  '(split-window-right split-window-below delete-window delete-other-windows
    other-window balance-windows display-line-numbers-mode toggle-truncate-lines
    visual-line-mode whitespace-mode read-only-mode revert-buffer
    comment-dwim comment-line indent-region sort-lines delete-duplicate-lines
    delete-trailing-whitespace untabify tabify upcase-region downcase-region
    query-replace query-replace-regexp occur find-file save-buffer
    save-some-buffers write-file kill-buffer switch-to-buffer ibuffer
    load-theme text-scale-increase text-scale-decrease text-scale-adjust
    hl-line-mode auto-revert-mode count-words count-words-region
    bookmark-set bookmark-jump bookmark-bmenu-list eval-buffer eval-region
    compile recompile shell eshell describe-key describe-function
    describe-variable apropos-command goto-line recenter-top-bottom
    undo undo-redo align-regexp ediff-buffers ediff-files
    hs-toggle-hiding hs-hide-all hs-show-all)
  "High-frequency core Emacs commands boosted in the bounded candidate pool.")

(defconst ai-islands-palette--excluded-command-regexp
  (rx (or "--"
          (seq bos (or "self-insert-command"
                       "digit-argument"
                       "negative-argument"
                       "universal-argument"
                       "undefined"
                       "ignore"
                       "keyboard-quit"
                       "abort-recursive-edit"
                       "exit-minibuffer"
                       "minibuffer-keyboard-quit"
                       "mouse-"
                       "mwheel-"
                       "pixel-scroll-"
                       "scroll-bar-"
                       "handle-"
                       "menu-bar-"
                       "tool-bar-"
                       "fringe-"
                       "ns-drag-"
                       "mac-mouse-"
                       "ai-islands-palette-"))))
  "Regexp of internal or pointer-only commands excluded from the AI catalog.")

(defconst ai-islands-palette--config-prefix-regexp
  (rx bos (or "my/" "git-islands-" "palette-islands-" "consult-"
              "lsp-bridge-" "project-" "xref-" "hs-" "mc/" "diff-hl-"
              "tab-line-" "magit-"))
  "Regexp of workspace/IDE command prefixes boosted in the candidate pool.")

;;;; Completion style (passthrough so natural-language input does not hide matches)

(defun ai-islands-palette--passthrough-try (string _table _predicate point)
  "Keep STRING and POINT unchanged for AI-matched command completion."
  (cons string point))

(defun ai-islands-palette--passthrough-all (_string table predicate _point)
  "Return all candidates of TABLE accepted by PREDICATE unchanged."
  (when-let* ((candidates (all-completions "" table predicate)))
    (nconc candidates 0)))

(add-to-list 'completion-styles-alist
             '(ai-islands-palette-passthrough
               ai-islands-palette--passthrough-try
               ai-islands-palette--passthrough-all
               "Show AI-matched command candidates unchanged."))

(add-to-list 'completion-category-overrides
             '(ai-islands-palette-command (styles ai-islands-palette-passthrough)))

;;;; Session state

(defvar ai-islands-palette-history nil
  "History of natural-language queries in `ai-islands-palette-search'.")

(defvar ai-islands-palette--session nil
  "Active minibuffer buffer for `ai-islands-palette-search', or nil.")

(defvar ai-islands-palette--origin-window nil
  "Editor window active when `ai-islands-palette-search' started.")

(defvar ai-islands-palette--origin-buffer nil
  "Buffer active when `ai-islands-palette-search' started.")

(defvar ai-islands-palette--handle nil
  "In-flight handle returned by `ai-islands-generate', or nil.")

(defvar ai-islands-palette--request-id 0
  "Monotonic request counter used to discard stale or cancelled callbacks.")

(defvar ai-islands-palette--state 'idle
  "Current session state: `idle', `searching', `ready', `empty', or `error'.")

(defvar ai-islands-palette--pending-query nil
  "Query currently being processed by the AI backend, or nil.")

(defvar ai-islands-palette--searched-query nil
  "Query that produced `ai-islands-palette--candidates', or nil.")

(defvar ai-islands-palette--last-input ""
  "Last observed trimmed minibuffer input in the active session.")

(defvar ai-islands-palette--catalog nil
  "Hash table mapping integer candidate id to catalog plist for active request.")

(defvar ai-islands-palette--candidates nil
  "List of propertized candidate strings currently shown in the palette.")

(defvar ai-islands-palette--result-index nil
  "Hash table mapping candidate string to validated match plist.")

(defvar ai-islands-palette--auto-search-once nil
  "Non-nil for one entry when switched explicitly from Commands with input.")

;;;; Keybinding and command introspection in the original buffer

(defun ai-islands-palette--keyboard-event-p (event)
  "Return non-nil if EVENT is a typed keyboard event, not pointer or frame."
  (let ((basic (event-basic-type event)))
    (not (or (memq basic '(menu-bar tool-bar tab-bar header-line mode-line
                           tab-line vertical-line horizontal-scroll-bar
                           vertical-scroll-bar left-fringe right-fringe
                           left-margin right-margin compose-last-chars
                           switch-frame delete-frame iconify-frame
                           make-frame-visible focus-in focus-out
                           select-window help-echo))
             (and (symbolp basic)
                  (string-match-p
                   "mouse\\|wheel\\|drag\\|touch\\|pinch\\|swipe"
                   (symbol-name basic)))))))

(defun ai-islands-palette--key-invokes-p (key command)
  "Return non-nil if KEY resolves to COMMAND in the current buffer."
  (let ((bound (key-binding key t)))
    (or (eq bound command)
        (and (symbolp bound)
             (eq (command-remapping bound) command)))))

(defun ai-islands-palette--valid-binding (command)
  "Return a valid keyboard key vector for COMMAND in the current buffer, or nil."
  (let ((preferred (where-is-internal command nil t)))
    (or (and preferred
             (vectorp preferred)
             (seq-every-p #'ai-islands-palette--keyboard-event-p preferred)
             (ai-islands-palette--key-invokes-p preferred command)
             preferred)
        (seq-find
         (lambda (key)
           (and (vectorp key)
                (seq-every-p #'ai-islands-palette--keyboard-event-p key)
                (ai-islands-palette--key-invokes-p key command)))
         (where-is-internal command nil nil)))))

(defun ai-islands-palette--walk-keymap (map table tier &optional depth)
  "Record keyboard-bound commands from MAP into TABLE with TIER.
DEPTH bounds prefix recursion."
  (let ((depth (or depth 0)))
    (when (and (< depth 4) (keymapp map))
      (map-keymap
       (lambda (event binding)
         (unless (or (consp event)
                     (not (ai-islands-palette--keyboard-event-p event)))
           (let ((binding (if (and (consp binding) (stringp (car binding)))
                              (cdr binding)
                            binding)))
             (cond
              ((eq event 'remap)
               (when (keymapp binding)
                 (map-keymap
                  (lambda (_old new)
                    (when (and (symbolp new) (commandp new)
                               (not (gethash new table)))
                      (puthash new tier table)))
                  binding)))
              ((keymapp binding)
               (let ((sub (if (symbolp binding) (indirect-function binding) binding)))
                 (when (eq (car-safe sub) 'keymap)
                   (ai-islands-palette--walk-keymap sub table tier (1+ depth)))))
              ((and (symbolp binding) (commandp binding))
               (unless (gethash binding table)
                 (puthash binding tier table)))))))
       map))))

(defun ai-islands-palette--active-bound-commands ()
  "Return hash table mapping commands bound in the current buffer to tier.
Tier is `local' for major/minor mode maps and `global' for `global-map'."
  (let ((table (make-hash-table :test #'eq))
        (maps (current-active-maps)))
    (dolist (map maps)
      (ai-islands-palette--walk-keymap
       map table (if (eq map global-map) 'global 'local)))
    table))

(defun ai-islands-palette--eligible-command-p (sym buffer)
  "Return non-nil if SYM is a real local command applicable to BUFFER."
  (and (symbolp sym)
       (commandp sym)
       (let ((fn (symbol-function sym)))
         (and fn (not (stringp fn)) (not (vectorp fn))))
       (not (get sym 'byte-obsolete-info))
       (not (string-match-p ai-islands-palette--excluded-command-regexp
                            (symbol-name sym)))
       (or (not (functionp read-extended-command-predicate))
           (ignore-errors (funcall read-extended-command-predicate sym buffer)))))

(defun ai-islands-palette--doc-first-line (sym &optional raw)
  "Return sanitized single-line summary of SYM's documentation, or \"\"."
  (if-let* ((doc (ignore-errors (documentation sym raw)))
            ((stringp doc))
            ((not (string-empty-p doc))))
      (let* ((line (car (split-string doc "\n")))
             (clean (string-trim (replace-regexp-in-string "[ \t\r\n]+" " " line))))
        (if (> (length clean) 120)
            (concat (substring clean 0 119) "…")
          clean))
    ""))

;;;; Query expansion & bounded candidate collection

(defun ai-islands-palette--query-tokens (query)
  "Return plist (:ascii TOKENS :cjk TERMS) extracted from QUERY."
  (let* ((lower (downcase (string-trim (or query ""))))
         (ascii nil)
         (cjk nil)
         (seen-ascii (make-hash-table :test #'equal))
         (seen-cjk (make-hash-table :test #'equal)))
    ;; Direct ASCII words / identifiers.
    (dolist (part (split-string lower "[^a-z0-9/_-]+" t))
      (dolist (sub (cons part (split-string part "[/_-]+" t)))
        (when (and (>= (length sub) 2) (not (gethash sub seen-ascii)))
          (puthash sub t seen-ascii)
          (push sub ascii))))
    ;; Chinese concept expansion -> English keywords.
    (dolist (entry ai-islands-palette--zh-synonyms)
      (when (string-search (car entry) lower)
        (dolist (kw (cdr entry))
          (unless (gethash kw seen-ascii)
            (puthash kw t seen-ascii)
            (push kw ascii)))))
    ;; Direct CJK substrings for commands with Chinese docstrings.
    (let ((pos 0))
      (while (string-match "\\cc+" lower pos)
        (let ((span (match-string 0 lower)))
          (setq pos (match-end 0))
          (when (and (>= (length span) 2) (not (gethash span seen-cjk)))
            (puthash span t seen-cjk)
            (push span cjk))
          (when (> (length span) 2)
            (dotimes (i (1- (length span)))
              (let ((bg (substring span i (+ i 2))))
                (unless (gethash bg seen-cjk)
                  (puthash bg t seen-cjk)
                  (push bg cjk))))))))
    (list :ascii (nreverse ascii) :cjk (nreverse cjk))))

(defun ai-islands-palette--score-command (sym name doc query-lower tokens
                                              bound-table history-table
                                              common-table mode-prefix)
  "Return (MATCH-SCORE . CONTEXT-SCORE) for SYM."
  (let ((match-score 0)
        (hits 0)
        (doc-lower (downcase doc))
        (ascii (plist-get tokens :ascii))
        (cjk (plist-get tokens :cjk)))
    (when (and (not (string-empty-p query-lower)) (equal name query-lower))
      (setq match-score (+ match-score 200)
            hits (1+ hits)))
    (dolist (tok ascii)
      (cond
       ((string-match-p (concat "\\(?:\\`\\|[-/]\\)" (regexp-quote tok)
                                "\\(?:\\'\\|[-/]\\)")
                        name)
        (setq match-score (+ match-score 32)
              hits (1+ hits)))
       ((string-search tok name)
        (setq match-score (+ match-score 20)
              hits (1+ hits)))
       ((and (not (string-empty-p doc-lower)) (string-search tok doc-lower))
        (setq match-score (+ match-score 12)
              hits (1+ hits)))))
    (when (and cjk (not (string-empty-p doc-lower)))
      (dolist (term cjk)
        (when (string-search term doc-lower)
          (setq match-score (+ match-score 24)
                hits (1+ hits)))))
    (when (> hits 1)
      (setq match-score (+ match-score (* 18 (1- hits)))))
    (let* ((tier (gethash sym bound-table))
           (ctx (+ (pcase tier ('local 18) ('global 6) (_ 0))
                   (if (gethash sym history-table) 12 0)
                   (if (and mode-prefix (string-prefix-p mode-prefix name)) 8 0)
                   (if (string-match-p ai-islands-palette--config-prefix-regexp name) 5 0)
                   (if (gethash sym common-table) 4 0))))
      (cons match-score ctx))))

(defun ai-islands-palette--buffer-context (buffer)
  "Return a compact non-sensitive context summary string for BUFFER."
  (with-current-buffer buffer
    (let* ((active-modes
            (seq-take
             (cl-loop for mode in '(lsp-bridge-mode diff-hl-mode hs-minor-mode
                                    multiple-cursors-mode flymake-mode
                                    visual-line-mode display-line-numbers-mode
                                    org-mode markdown-mode)
                      when (and (boundp mode) (symbol-value mode))
                      collect (symbol-name mode))
             6))
           (has-project (and (fboundp 'project-current)
                             (ignore-errors (project-current nil))
                             t)))
      (format "major-mode=%s, read-only=%s, region-active=%s, project=%s%s"
              major-mode
              (if buffer-read-only "yes" "no")
              (if (use-region-p) "yes" "no")
              (if has-project "yes" "no")
              (if active-modes
                  (format ", active-modes=%s" (string-join active-modes ","))
                "")))))

(defun ai-islands-palette--collect-candidates (query buffer &optional limit)
  "Collect a bounded catalog of real commands for QUERY in BUFFER.
Returns plist (:entries LIST :by-id HASH-TABLE :context STRING).
At most LIMIT (default `ai-islands-palette-max-candidates') entries are
returned, numbered sequentially starting from 1."
  (let* ((limit (max 1 (or limit ai-islands-palette-max-candidates 120)))
         (query-lower (downcase (string-trim (or query ""))))
         (tokens (ai-islands-palette--query-tokens query))
         (history-table (make-hash-table :test #'eq))
         (common-table (make-hash-table :test #'eq)))
    (dolist (item (seq-take (bound-and-true-p extended-command-history) 40))
      (when-let* ((sym (and (stringp item) (intern-soft item))))
        (puthash sym t history-table)))
    (dolist (sym ai-islands-palette--common-commands)
      (puthash sym t common-table))
    (with-current-buffer buffer
      (let* ((overriding-local-map nil)
             (overriding-terminal-local-map nil)
             (bound-table (ai-islands-palette--active-bound-commands))
             (mode-name (symbol-name major-mode))
             (mode-prefix (and (string-suffix-p "-mode" mode-name)
                               (concat (substring mode-name 0 -5) "-")))
             (matched nil)
             (contextual nil)
             (context (ai-islands-palette--buffer-context buffer)))
        (mapatoms
         (lambda (sym)
           (when (ai-islands-palette--eligible-command-p sym buffer)
             (let* ((name (symbol-name sym))
                    (doc (ai-islands-palette--doc-first-line sym t))
                    (scores (ai-islands-palette--score-command
                             sym name doc query-lower tokens
                             bound-table history-table common-table mode-prefix))
                    (mscore (car scores))
                    (cscore (cdr scores)))
               (cond
                ((> mscore 0)
                 (push (list (+ mscore cscore) mscore name sym doc) matched))
                ((> cscore 0)
                 (push (list cscore 0 name sym doc) contextual)))))))
        (let* ((cmp (lambda (a b)
                      (or (> (nth 0 a) (nth 0 b))
                          (and (= (nth 0 a) (nth 0 b))
                               (or (> (nth 1 a) (nth 1 b))
                                   (and (= (nth 1 a) (nth 1 b))
                                        (or (< (length (nth 2 a)) (length (nth 2 b)))
                                            (and (= (length (nth 2 a)) (length (nth 2 b)))
                                                 (string< (nth 2 a) (nth 2 b))))))))))
               (sorted-matched (sort matched cmp))
               (sorted-context (sort contextual cmp))
               (reserve (min (length sorted-context)
                             (max 1 (round (* 0.2 limit)))))
               (match-quota (if (< (length sorted-matched) (- limit reserve))
                                (length sorted-matched)
                              (- limit reserve)))
               (chosen (nconc (seq-take sorted-matched match-quota)
                              (seq-take sorted-context (- limit match-quota))))
               ;; If contextual had fewer items than remaining budget, backfill from matched.
               (chosen (if (< (length chosen) limit)
                           (nconc chosen
                                  (seq-take (nthcdr match-quota sorted-matched)
                                            (- limit (length chosen))))
                         chosen))
               (preferred
                (when ai-islands-palette-preferred-commands-function
                  (cl-loop for cmd in (delete-dups
                                       (copy-sequence (funcall ai-islands-palette-preferred-commands-function)))
                           when (ai-islands-palette--eligible-command-p cmd buffer)
                           collect (list 0 0 (symbol-name cmd) cmd
                                         (ai-islands-palette--doc-first-line cmd t)))))
               (chosen (if preferred
                           (seq-take (cl-delete-duplicates
                                      (append (seq-take sorted-matched (/ limit 4))
                                              (seq-take preferred (/ (* 2 limit) 3))
                                              chosen)
                                      :key (lambda (row) (nth 3 row)) :test #'eq :from-end t)
                                     limit)
                         chosen))
               (by-id (make-hash-table :test #'eql))
               (entries nil)
               (id 0))
          (dolist (item chosen)
            (let* ((sym (nth 3 item))
                   (name (nth 2 item))
                   (doc (nth 4 item))
                   (key-vec (ai-islands-palette--valid-binding sym))
                   (key-desc (and key-vec (key-description key-vec))))
              (setq id (1+ id))
              (let ((entry (list :id id
                                 :command sym
                                 :name name
                                 :key key-desc
                                 :key-vector key-vec
                                 :doc doc)))
                (puthash id entry by-id)
                (push entry entries))))
          (list :entries (nreverse entries)
                :by-id by-id
                :context context))))))

;;;; Prompt construction & local JSON validation

(defun ai-islands-palette--instruction ()
  "Return the system instruction for `palette-command-search'."
  (format
   (concat
    "You match a user's natural-language command search request (Chinese, English, or mixed) "
    "to real Emacs commands ONLY from the numbered candidate list in the input.\n"
    "Rules:\n"
    "1. Select ONLY candidate `id' integers that exist in the provided list. "
    "Never invent command names, bindings, or ids.\n"
    "2. Return at most %d best matches ordered from most relevant to least relevant. "
    "If no candidate fits, return an empty list.\n"
    "3. Output ONLY a single JSON object matching:\n"
    "   {\"matches\": [{\"id\": 1, \"reason\": \"short explanation\"}]}\n"
    "4. Write each `reason' concisely (under 40 characters) in the user's language.\n"
    "5. Never output Elisp, shell commands, or prose outside the JSON object.")
   (max 1 (or ai-islands-palette-max-results 10))))

(defun ai-islands-palette--format-input (query catalog)
  "Format QUERY and CATALOG into the prompt input string."
  (let ((entries (plist-get catalog :entries))
        (context (plist-get catalog :context)))
    (concat
     "Query: " (replace-regexp-in-string "[\r\n]+" " " (string-trim query)) "\n"
     "Context: " (or context "") "\n"
     "Candidates (id | command | key | summary):\n"
     (mapconcat
      (lambda (entry)
        (format "%d | %s | %s | %s"
                (plist-get entry :id)
                (plist-get entry :name)
                (or (plist-get entry :key) "-")
                (let ((doc (or (plist-get entry :doc) "")))
                  (if (> (length doc) 90)
                      (concat (substring doc 0 89) "…")
                    doc))))
      entries
      "\n"))))

(defun ai-islands-palette--alist-get (key alist)
  "Return value for symbol KEY in ALIST, tolerating string keys."
  (when (listp alist)
    (if-let* ((cell (assq key alist)))
        (cdr cell)
      (when-let* ((cell (assoc (symbol-name key) alist)))
        (cdr cell)))))

(defun ai-islands-palette--sanitize-reason (reason)
  "Return sanitized single-line REASON string, or nil."
  (when (stringp reason)
    (let ((clean (string-trim (replace-regexp-in-string "[ \t\r\n]+" " " reason))))
      (unless (string-empty-p clean)
        (if (> (length clean) 80)
            (concat (substring clean 0 79) "…")
          clean)))))

(defun ai-islands-palette--extract-match-list (value)
  "Extract the raw match alist list from parsed JSON VALUE, or `:invalid'."
  (cond
   ((or (null value) (eq value :null)) nil)
   ((not (listp value)) :invalid)
   ((or (assq 'matches value) (assoc "matches" value))
    (let ((matches (ai-islands-palette--alist-get 'matches value)))
      (cond
       ((or (null matches) (eq matches :null)) nil)
       ((listp matches) matches)
       (t :invalid))))
   ((and (consp (car value))
         (or (assq 'id (car value)) (assoc "id" (car value))))
    value)
   (t :invalid)))

(defun ai-islands-palette--validate-response (value by-id &optional max-results)
  "Validate parsed JSON VALUE against local BY-ID candidate table.
Returns plist (:valid LIST :rejected COUNT :invalid-schema BOOL).
Every item in :valid maps strictly to a real local command symbol from BY-ID."
  (let ((raw-matches (ai-islands-palette--extract-match-list value))
        (limit (max 1 (or max-results ai-islands-palette-max-results 10))))
    (if (eq raw-matches :invalid)
        (list :valid nil :rejected 0 :invalid-schema t)
      (let ((seen-ids (make-hash-table :test #'eql))
            (seen-cmds (make-hash-table :test #'eq))
            (valid nil)
            (rejected 0))
        (dolist (item raw-matches)
          (if (not (and (listp item) (consp item)))
              (setq rejected (1+ rejected))
            (let* ((id (ai-islands-palette--alist-get 'id item))
                   (entry (and (integerp id) (gethash id by-id)))
                   (cmd (and entry (plist-get entry :command))))
              (cond
               ((or (not (integerp id))
                    (not entry)
                    (not (symbolp cmd))
                    (not (commandp cmd)))
                (setq rejected (1+ rejected)))
               ((or (gethash id seen-ids) (gethash cmd seen-cmds))
                nil)
               ((< (length valid) limit)
                (puthash id t seen-ids)
                (puthash cmd t seen-cmds)
                (push (append (copy-sequence entry)
                              (list :reason (ai-islands-palette--sanitize-reason
                                             (ai-islands-palette--alist-get 'reason item))))
                      valid))))))
        (list :valid (nreverse valid)
              :rejected rejected
              :invalid-schema nil)))))

;;;; Candidate rendering & completion table

(defun ai-islands-palette--detail-string (entry)
  "Return footer detail string for validated command ENTRY."
  (let ((reason (plist-get entry :reason))
        (doc (plist-get entry :doc))
        (name (plist-get entry :name)))
    (cond
     ((and reason (not (string-empty-p (or doc ""))))
      (format "%s · %s" reason doc))
     (reason reason)
     ((not (string-empty-p (or doc ""))) doc)
     (t name))))

(defun ai-islands-palette--make-candidate (entry)
  "Return propertized completion candidate string for validated ENTRY."
  (let ((cand (copy-sequence (plist-get entry :name))))
    (when (and ai-islands-palette-command-icon (> (length cand) 0))
      (put-text-property 0 1 'palette-islands-icon
                         ai-islands-palette-command-icon cand))
    (when (> (length cand) 0)
      (put-text-property 0 1 'palette-islands-detail
                         (ai-islands-palette--detail-string entry) cand))
    cand))

(defun ai-islands-palette--format-key (entry)
  "Return formatted keybinding string for ENTRY, or nil."
  (let ((key-vec (plist-get entry :key-vector))
        (key-desc (plist-get entry :key)))
    (cond
     ((and key-vec (fboundp 'my/completion-keys))
      (my/completion-keys key-vec))
     (key-desc
      (propertize key-desc 'face 'shadow)))))

(defun ai-islands-palette--annotate (cand)
  "Return annotation suffix (reason and original-window key) for CAND."
  (when-let* ((index ai-islands-palette--result-index)
              (entry (gethash (substring-no-properties cand) index)))
    (let* ((ann-height (or (bound-and-true-p palette-islands-annotation-height) 0.85))
           (key-text (ai-islands-palette--format-key entry))
           (key-width (if key-text (string-width key-text) 0))
           (room (or (and (fboundp 'palette-islands-text-width)
                          (palette-islands-text-width))
                     72))
           (reason-max (max 10 (- room (string-width cand) key-width 6)))
           (reason (plist-get entry :reason))
           (reason-text
            (when (and reason (> reason-max 4))
              (concat "  "
                      (propertize (truncate-string-to-width reason reason-max nil nil "…")
                                  'face `(:inherit shadow :height ,ann-height)))))
           (key-part
            (when key-text
              (if (and (fboundp 'palette-islands-active-placement)
                       (palette-islands-active-placement)
                       (fboundp 'palette-islands-draw-right-space)
                       (fboundp 'palette-islands-candidates-text-end))
                  (concat (palette-islands-draw-right-space
                           key-text (palette-islands-candidates-text-end)
                           (current-buffer))
                          key-text)
                (concat "  " key-text)))))
      (concat (or reason-text "") (or key-part "")))))

(defun ai-islands-palette--table (string predicate action)
  "Completion table serving validated AI command candidates."
  (if (eq action 'metadata)
      '(metadata (category . ai-islands-palette-command)
                 (display-sort-function . identity)
                 (cycle-sort-function . identity)
                 (annotation-function . ai-islands-palette--annotate))
    (complete-with-action action ai-islands-palette--candidates string predicate)))

;;;; UI updates (layout-safe: status/action text and minibuffer list only)

(defun ai-islands-palette--set-status (text)
  "Update panel footer status to TEXT without touching editor layout."
  (when (and (buffer-live-p ai-islands-palette--session)
             (fboundp 'palette-islands-set-status))
    (with-current-buffer ai-islands-palette--session
      (palette-islands-set-status
       (when text (propertize text 'face 'shadow))))))

(defun ai-islands-palette--set-action (key description)
  "Update panel footer action hint without touching editor layout."
  (when (and (buffer-live-p ai-islands-palette--session)
             (fboundp 'palette-islands-set-action))
    (with-current-buffer ai-islands-palette--session
      (palette-islands-set-action key description))))

(defun ai-islands-palette--refresh-list ()
  "Refresh Vertico candidates inside the active minibuffer only."
  (when (and (buffer-live-p ai-islands-palette--session)
             (minibufferp ai-islands-palette--session t))
    (with-current-buffer ai-islands-palette--session
      (when (bound-and-true-p vertico--input)
        (setq vertico--lock-candidate nil
              vertico--input t)
        (vertico--exhibit)))))

;;;; Request lifecycle & cancellation

(defun ai-islands-palette--cancel-active ()
  "Cancel any in-flight AI command search request and invalidate callbacks."
  (cl-incf ai-islands-palette--request-id)
  (let ((handle ai-islands-palette--handle))
    (setq ai-islands-palette--handle nil
          ai-islands-palette--pending-query nil)
    (when (and handle (fboundp 'ai-islands-cancel))
      (ignore-errors (ai-islands-cancel handle)))))

(defun ai-islands-palette--ensure-backend ()
  "Ensure `ai-islands-generate' is loaded and callable."
  (or (fboundp 'ai-islands-generate)
      (progn
        (require 'ai-islands nil t)
        (fboundp 'ai-islands-generate))))

(defun ai-islands-palette--handle-finish (req-id session query catalog result)
  "Handle async completion RESULT for REQ-ID in SESSION."
  (when (and (= req-id ai-islands-palette--request-id)
             (eq session ai-islands-palette--session)
             (buffer-live-p session)
             (minibufferp session t))
    (setq ai-islands-palette--handle nil
          ai-islands-palette--pending-query nil)
    (let ((status (plist-get result :status)))
      (pcase status
        ('ok
         (let* ((validation (ai-islands-palette--validate-response
                             (plist-get result :value)
                             (plist-get catalog :by-id)))
                (valid (plist-get validation :valid))
                (invalid-schema (plist-get validation :invalid-schema))
                (rejected (plist-get validation :rejected))
                (index (make-hash-table :test #'equal))
                (cands nil))
           (dolist (entry valid)
             (let ((cand (ai-islands-palette--make-candidate entry)))
               (puthash (substring-no-properties cand) entry index)
               (push cand cands)))
           (setq ai-islands-palette--candidates (nreverse cands)
                 ai-islands-palette--result-index index
                 ai-islands-palette--searched-query query
                 ai-islands-palette--state (if ai-islands-palette--candidates 'ready 'empty))
           (cond
            (ai-islands-palette--candidates
             (ai-islands-palette--set-status nil)
             (ai-islands-palette--set-action "RET" "Run"))
            (invalid-schema
             (ai-islands-palette--set-status "AI returned an invalid response")
             (ai-islands-palette--set-action "RET" "Retry"))
            ((> rejected 0)
             (ai-islands-palette--set-status "No valid local commands matched")
             (ai-islands-palette--set-action "RET" "Retry"))
            (t
             (ai-islands-palette--set-status "No matching commands found")
             (ai-islands-palette--set-action "RET" "Retry")))
           (ai-islands-palette--refresh-list)))
        ('error
         (setq ai-islands-palette--candidates nil
               ai-islands-palette--result-index (make-hash-table :test #'equal)
               ai-islands-palette--searched-query nil
               ai-islands-palette--state 'error)
         (let ((msg (or (plist-get result :message) "Request failed")))
           (ai-islands-palette--set-status (format "AI error: %s" msg))
           (ai-islands-palette--set-action "RET" "Retry"))
         (ai-islands-palette--refresh-list))
        ('cancelled
         (setq ai-islands-palette--state
               (if ai-islands-palette--candidates 'ready 'idle))
         (ai-islands-palette--set-status "Search cancelled")
         (ai-islands-palette--set-action "RET" "Search"))
        (_
         (setq ai-islands-palette--state 'error)
         (ai-islands-palette--set-status "Unexpected AI response")
         (ai-islands-palette--set-action "RET" "Retry"))))))

(defun ai-islands-palette--start-search (query)
  "Cancel any active request and start an async AI command search for QUERY."
  (let ((query (string-trim (or query "")))
        (session ai-islands-palette--session)
        (origin-buffer ai-islands-palette--origin-buffer))
    (ai-islands-palette--cancel-active)
    (cond
     ((string-empty-p query)
      (setq ai-islands-palette--state 'idle)
      (ai-islands-palette--set-status "Describe a command, then press RET to search")
      (ai-islands-palette--set-action "RET" "Search"))
     ((not (buffer-live-p origin-buffer))
      (setq ai-islands-palette--state 'error)
      (ai-islands-palette--set-status "Original buffer is no longer live"))
     ((not (ai-islands-palette--ensure-backend))
      (setq ai-islands-palette--state 'error)
      (ai-islands-palette--set-status "AI backend is not available"))
     (t
      (add-to-history 'ai-islands-palette-history query)
      (let* ((catalog (ai-islands-palette--collect-candidates query origin-buffer))
             (entries (plist-get catalog :entries)))
        (if (null entries)
            (progn
              (setq ai-islands-palette--candidates nil
                    ai-islands-palette--result-index (make-hash-table :test #'equal)
                    ai-islands-palette--searched-query query
                    ai-islands-palette--state 'empty)
              (ai-islands-palette--set-status "No eligible commands in this buffer")
              (ai-islands-palette--refresh-list))
          (let* ((req-id (cl-incf ai-islands-palette--request-id))
                 (instruction (ai-islands-palette--instruction))
                 (input-text (ai-islands-palette--format-input query catalog))
                 (finished nil))
            (setq ai-islands-palette--catalog (plist-get catalog :by-id)
                  ai-islands-palette--pending-query query
                  ai-islands-palette--state 'searching)
            (ai-islands-palette--set-status "Searching with AI…")
            (ai-islands-palette--set-action "C-g" "Cancel")
            (condition-case err
                (let ((handle
                       (ai-islands-generate
                        :task 'palette-command-search
                        :instruction instruction
                        :input input-text
                        :output 'json
                        :on-finish
                        (lambda (result)
                          (setq finished t)
                          (ai-islands-palette--handle-finish
                           req-id session query catalog result)))))
                  (when (and (not finished)
                             (= req-id ai-islands-palette--request-id))
                    (setq ai-islands-palette--handle handle)))
              (error
               (when (= req-id ai-islands-palette--request-id)
                 (setq ai-islands-palette--handle nil
                       ai-islands-palette--pending-query nil
                       ai-islands-palette--state 'error)
                 (ai-islands-palette--set-status
                  (format "AI error: %s" (error-message-string err)))
                 (ai-islands-palette--set-action "RET" "Retry")))))))))))

;;;; Interactive minibuffer commands

(defun ai-islands-palette--selected-candidate ()
  "Return the currently highlighted validated candidate string, or nil."
  (cond
   ((and (bound-and-true-p vertico-mode)
         (fboundp 'vertico--candidate)
         (boundp 'vertico--index)
         (>= vertico--index 0))
    (vertico--candidate))
   ((and ai-islands-palette--result-index
         (gethash (minibuffer-contents-no-properties)
                  ai-islands-palette--result-index))
    (minibuffer-contents-no-properties))
   (t (car ai-islands-palette--candidates))))

(defun ai-islands-palette--accept-selected ()
  "Exit the minibuffer with the currently selected validated candidate."
  (when-let* ((cand (ai-islands-palette--selected-candidate))
              (key (substring-no-properties cand))
              (entry (and ai-islands-palette--result-index
                          (gethash key ai-islands-palette--result-index)))
              (cmd (plist-get entry :command))
              ((and (symbolp cmd) (commandp cmd))))
    (delete-minibuffer-contents)
    (insert key)
    (exit-minibuffer)))

(defun ai-islands-palette-trigger-search ()
  "Explicitly trigger AI command search for the current minibuffer input."
  (interactive)
  (when (eq (current-buffer) ai-islands-palette--session)
    (ai-islands-palette--start-search (minibuffer-contents-no-properties))))

(defun ai-islands-palette-confirm-or-search ()
  "Run the selected command if ready for current input, else trigger AI search."
  (interactive)
  (when (eq (current-buffer) ai-islands-palette--session)
    (let ((input (string-trim (minibuffer-contents-no-properties))))
      (cond
       ((string-empty-p input)
        (ai-islands-palette--set-status "Describe a command, then press RET to search")
        (ai-islands-palette--set-action "RET" "Search"))
       ((and (eq ai-islands-palette--state 'ready)
             ai-islands-palette--candidates
             (or (equal input ai-islands-palette--searched-query)
                 (and ai-islands-palette--result-index
                      (gethash input ai-islands-palette--result-index))))
        (ai-islands-palette--accept-selected))
       ((and (eq ai-islands-palette--state 'searching)
             (equal input ai-islands-palette--pending-query))
        (ai-islands-palette--set-status "Searching with AI…"))
       (t
        (ai-islands-palette--start-search input))))))

(defvar-keymap ai-islands-palette-minibuffer-map
  :doc "Keymap active inside `ai-islands-palette-search'."
  "RET" #'ai-islands-palette-confirm-or-search
  "<return>" #'ai-islands-palette-confirm-or-search
  "<remap> <exit-minibuffer>" #'ai-islands-palette-confirm-or-search
  "C-<return>" #'ai-islands-palette-trigger-search
  "C-c C-c" #'ai-islands-palette-trigger-search)

(defun ai-islands-palette--on-post-command ()
  "Update footer hint when input changes; never trigger search or alter layout."
  (when (eq (current-buffer) ai-islands-palette--session)
    (let ((input (string-trim (minibuffer-contents-no-properties))))
      (unless (equal input ai-islands-palette--last-input)
        (setq ai-islands-palette--last-input input)
        (cond
         ((string-empty-p input)
          (ai-islands-palette--set-status
           "Describe a command, then press RET to search")
          (ai-islands-palette--set-action "RET" "Search"))
         ((and (eq ai-islands-palette--state 'ready)
               ai-islands-palette--candidates
               (or (equal input ai-islands-palette--searched-query)
                   (and ai-islands-palette--result-index
                        (gethash input ai-islands-palette--result-index))))
          (ai-islands-palette--set-status nil)
          (ai-islands-palette--set-action "RET" "Run"))
         ((and (eq ai-islands-palette--state 'searching)
               (equal input ai-islands-palette--pending-query))
          (ai-islands-palette--set-status "Searching with AI…")
          (ai-islands-palette--set-action "C-g" "Cancel"))
         (t
          (ai-islands-palette--set-status "Press RET to search with AI")
          (ai-islands-palette--set-action "RET" "Search")))))))

(defun ai-islands-palette--on-minibuffer-exit ()
  "Cancel any active request when the AI command search minibuffer exits."
  (when (eq (current-buffer) ai-islands-palette--session)
    (ai-islands-palette--cancel-active)))

(defun ai-islands-palette--setup ()
  "Configure the minibuffer for `ai-islands-palette-search'."
  (setq ai-islands-palette--session (current-buffer)
        ai-islands-palette--last-input (string-trim (minibuffer-contents-no-properties)))
  (setq-local completion-styles '(ai-islands-palette-passthrough)
              history-add-new-input nil)
  (use-local-map (make-composed-keymap ai-islands-palette-minibuffer-map
                                       (current-local-map)))
  (add-hook 'post-command-hook #'ai-islands-palette--on-post-command nil t)
  (add-hook 'minibuffer-exit-hook #'ai-islands-palette--on-minibuffer-exit nil t)
  (if (and ai-islands-palette--auto-search-once
           (not (string-empty-p ai-islands-palette--last-input)))
      (progn
        (setq ai-islands-palette--auto-search-once nil)
        (ai-islands-palette--start-search ai-islands-palette--last-input))
    (setq ai-islands-palette--auto-search-once nil)
    (ai-islands-palette--set-status
     (if (string-empty-p ai-islands-palette--last-input)
         "Describe a command, then press RET to search"
       "Press RET to search with AI"))
    (ai-islands-palette--set-action "RET" "Search")))

;;;; Public entrypoints

(defun ai-islands-palette--search-kind ()
  "Return the `palette-islands-search-kinds' kind symbol for AI search."
  (car (seq-find (lambda (entry)
                   (eq (nth 3 entry) #'ai-islands-palette-search))
                 (bound-and-true-p palette-islands-search-kinds))))

;;;###autoload
(defun ai-islands-palette-search (&optional initial-input)
  "Search real local commands by natural-language description (Chinese or English).
Press RET (or C-RET) to explicitly run an async AI search, then press RET on
a validated candidate to invoke the real command in the original buffer.
When called programmatically, INITIAL-INPUT pre-fills the minibuffer."
  (interactive)
  ;; Cancel any earlier in-flight request on re-entry.
  (ai-islands-palette--cancel-active)
  (let* ((origin-window (if (minibuffer-window-active-p (selected-window))
                            (or (minibuffer-selected-window) (selected-window))
                          (selected-window)))
         (origin-buffer (if (window-live-p origin-window)
                            (window-buffer origin-window)
                          (current-buffer)))
         ;; Save outer state in case of recursive minibuffer entry.
         (prev-session ai-islands-palette--session)
         (prev-origin-window ai-islands-palette--origin-window)
         (prev-origin-buffer ai-islands-palette--origin-buffer)
         (prev-state ai-islands-palette--state)
         (prev-searched ai-islands-palette--searched-query)
         (prev-last-input ai-islands-palette--last-input)
         (prev-catalog ai-islands-palette--catalog)
         (prev-candidates ai-islands-palette--candidates)
         (prev-result-index ai-islands-palette--result-index)
         (chosen-entry nil))
    (setq ai-islands-palette--session nil
          ai-islands-palette--origin-window origin-window
          ai-islands-palette--origin-buffer origin-buffer
          ai-islands-palette--state 'idle
          ai-islands-palette--pending-query nil
          ai-islands-palette--searched-query nil
          ai-islands-palette--last-input ""
          ai-islands-palette--catalog nil
          ai-islands-palette--candidates nil
          ai-islands-palette--result-index (make-hash-table :test #'equal))
    (unwind-protect
        (let ((choice
               ;; Append after `palette-islands--setup' (50) and
               ;; `palette-islands-search--setup' (90) so initial input and
               ;; panel overlays are already in place.
               (minibuffer-with-setup-hook (:append #'ai-islands-palette--setup)
                 (completing-read "AI Command: "
                                  #'ai-islands-palette--table
                                  nil t initial-input
                                  'ai-islands-palette-history))))
          (when (and (stringp choice) ai-islands-palette--result-index)
            (setq chosen-entry
                  (gethash (substring-no-properties choice)
                           ai-islands-palette--result-index))))
      (ai-islands-palette--cancel-active)
      (setq ai-islands-palette--auto-search-once nil
            ai-islands-palette--session prev-session
            ai-islands-palette--origin-window prev-origin-window
            ai-islands-palette--origin-buffer prev-origin-buffer
            ai-islands-palette--state prev-state
            ai-islands-palette--searched-query prev-searched
            ai-islands-palette--last-input prev-last-input
            ai-islands-palette--catalog prev-catalog
            ai-islands-palette--candidates prev-candidates
            ai-islands-palette--result-index prev-result-index))
    ;; Only invoke a locally validated real command after human RET.
    (when-let* ((cmd (plist-get chosen-entry :command))
                ((and (buffer-live-p origin-buffer)
                      (ai-islands-palette--eligible-command-p cmd origin-buffer))))
      (when (and (window-live-p origin-window)
                 (not (eq (selected-window) origin-window)))
        (select-window origin-window))
      (when (and (buffer-live-p origin-buffer)
                 (not (eq (current-buffer) origin-buffer)))
        (set-buffer origin-buffer))
      (setq this-command cmd)
      (command-execute cmd))))

;;;###autoload
(defun ai-islands-palette-switch-from-commands ()
  "Switch from the Commands palette to AI command search with current input.
When called inside `palette-islands-search', switches seamlessly to the
registered AI search kind.  When called from standalone `M-x', exits the
minibuffer and opens `ai-islands-palette-search' with the typed input."
  (interactive)
  (cond
   ((eq (current-buffer) ai-islands-palette--session)
    (ai-islands-palette-trigger-search))
   ((not (minibufferp (current-buffer) t))
    (call-interactively #'ai-islands-palette-search))
   (t
    (let* ((input (string-trim
                   (if (and (bound-and-true-p palette-islands-search--current)
                            (fboundp 'palette-islands-search--typed))
                       (palette-islands-search--typed)
                     (minibuffer-contents-no-properties))))
           (kind (ai-islands-palette--search-kind)))
      (setq ai-islands-palette--auto-search-once
            (and ai-islands-palette-trigger-on-switch
                 (not (string-empty-p input))))
      (if (and (bound-and-true-p palette-islands-search--current)
               kind
               (fboundp 'palette-islands-search--switch))
          (palette-islands-search--switch kind (unless (string-empty-p input) input))
        (run-at-time 0 nil #'ai-islands-palette-search
                     (unless (string-empty-p input) input))
        (abort-recursive-edit))))))

(provide 'ai-islands-palette)
;;; ai-islands-palette.el ends here
