;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; typescript-mode のキーワード色付けのテスト。
;;;
;;; 描画結果は Lisp から読めないので、core が色付けに使うのと同じ判定
;;; (keyword-hash-table への gethash) をなぞる。typescript-mode は
;;; javascript-mode の派生なので、JavaScript のキーワード (function, const,
;;; return ...) に加えて TypeScript 固有のキーワード (interface, type,
;;; enum ...) が色付け対象でなければならない。

(require "javascript-mode")

(defun typescript-test-keyword-table ()
  "typescript-mode を掛けたバッファの keyword-hash-table を返す"
  (let ((buf (create-new-buffer " *typescript-mode test*")))
    (unwind-protect
	(save-excursion
	  (set-buffer buf)
	  (insert "interface Foo {}\nfunction f() { return 1; }\n")
	  (ed::typescript-mode)
	  (and (boundp 'ed::keyword-hash-table)
	       ed::keyword-hash-table))
      (progn
	(set-buffer-modified-p nil buf)
	(ignore-errors (delete-buffer buf))))))

(deftest typescript-mode-arms-keyword-hash-table ()
  "typescript-mode で keyword-hash-table が有効になること"
  (not (null (typescript-test-keyword-table)))
  => t)

(deftest typescript-mode-decorates-typescript-keywords ()
  "TypeScript 固有のキーワードが色付け対象であること"
  (let ((table (typescript-test-keyword-table)))
    (and table
	 (every #'(lambda (kw) (gethash kw table))
		'("interface" "type" "enum" "implements" "namespace"))))
  => non-nil)

(deftest typescript-mode-decorates-javascript-keywords ()
  "JavaScript との parity: JS のキーワードも色付け対象であること。
TS のコードは function/const/return なしには書けないので、これらが
色付けされなければ色付けが効いていないも同然。"
  (let ((table (typescript-test-keyword-table)))
    (and table
	 (every #'(lambda (kw) (gethash kw table))
		'("function" "const" "let" "var" "return" "if" "class"))))
  => non-nil)

(deftest typescript-mode-keyword-table-superset-of-javascript ()
  "javascript-mode のテーブルに載っているキーワードはすべて
typescript-mode のテーブルにも載っていること (parity の定義)"
  (require "javascript-mode")
  (let ((ts-table (typescript-test-keyword-table)))
    (and ts-table
	 ed::*javascript-keyword-hash-table*
	 (let ((missing nil))
	   (maphash #'(lambda (kw v)
			(and (stringp kw)
			     (not (gethash kw ts-table))
			     (push kw missing)))
		    ed::*javascript-keyword-hash-table*)
	   missing)))
  => nil)
