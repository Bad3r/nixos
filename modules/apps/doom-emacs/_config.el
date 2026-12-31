;; _doomdir.nix puts the generated settings and key bindings in front of this.

(add-to-list 'auto-mode-alist '("\\.jsonl\\'" . json-ts-mode))
(add-to-list 'auto-mode-alist '("\\.ndjson\\'" . json-ts-mode))
(add-to-list 'auto-mode-alist '("\\.toml\\'" . toml-ts-mode))

(defun vx/arabic-view-on ()
  (interactive)
  (setq-local bidi-paragraph-direction 'right-to-left)
  (visual-line-mode 1))

(defun vx/arabic-view-off ()
  (interactive)
  (setq-local bidi-paragraph-direction nil)
  (visual-line-mode -1))

(defun vx/arabic-view-toggle ()
  (interactive)
  (if (eq bidi-paragraph-direction 'right-to-left)
      (vx/arabic-view-off)
    (vx/arabic-view-on)))

(defun vx/arabic-view-split ()
  (interactive)
  (split-window-right)
  (other-window 1)
  (vx/arabic-view-on))

;; Set in the buffer, because Doom otherwise takes the JSON language server,
;; which spreads each record over several lines.
(add-hook! 'json-ts-mode-hook
  (when (and buffer-file-name
             (string-match-p "\\.\\(jsonl\\|ndjson\\)\\'" buffer-file-name))
    (setq-local +format-with 'jq-jsonl)))

(after! apheleia
  (set-formatter! 'biome '("biome" "format" "--stdin-file-path" filepath "--html-formatter-enabled=true")
    :modes '(css-mode css-ts-mode
             html-mode html-ts-mode
             js-mode js-ts-mode
             js-json-mode json-mode json-ts-mode
             typescript-mode typescript-ts-mode tsx-ts-mode
             web-mode))
  (set-formatter! 'ruff :modes '(python-mode python-ts-mode))
  (set-formatter! 'jq-jsonl '("jq" "-c" "."))
  (set-formatter! 'lsp :modes '(yaml-mode yaml-ts-mode))
  (setq apheleia-mode-alist
        (cl-remove-if
         (lambda (entry)
           (let ((formatter (cdr entry)))
             (and (symbolp formatter)
                  (string-prefix-p "prettier" (symbol-name formatter)))))
         apheleia-mode-alist))
  (setq apheleia-formatters
        (cl-remove-if
         (lambda (entry)
           (string-prefix-p "prettier" (symbol-name (car entry))))
         apheleia-formatters)))
