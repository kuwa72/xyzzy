;;; -*- Mode: Lisp; Package: USER; Encoding: utf-8 -*-
;;;
;;; Tests for misc/dx-probe.l — the parts that do not need real Windows.
;;; 実機コンテキスト (windows/wsl) の実行は tools/dx-probe-run.sh の仕事で、
;;; ここで守るのはハーネスロジックそのもの:
;;;   - 言語テーブルとサンプル/フィクスチャの整合
;;;   - フィクスチャのコンパイラ出力が errors.l のパーサで正しい行に着地する

(defparameter *dx-probe-file* "misc/dx-probe.l")

;; DX_PROBE_CTX を立てずに load するので関数定義だけ行われ、probe は走らない。
(load *dx-probe-file*)

(defun dx-test-samples-root ()
  (merge-pathnames "misc/dx-probe/samples" (cwd)))

(defun dx-test-spec (lang)
  (find lang *dx-langs* :key #'car))

(deftest dx-probe-lang-table-covers-ten-languages ()
  "10 言語すべてがテーブルにある"
  (sort (copy-list (mapcar #'car *dx-langs*)) #'string-lessp)
  => (clojure java kotlin lisp php python ruby rust scheme typescript))

(deftest dx-probe-samples-exist ()
  "各言語のサンプルソースが実際に配置されている"
  (mapcar #'(lambda (spec)
	      (file-exist-p
	       (dx-join (dx-test-samples-root)
			(getf (cdr spec) :subdir)
			(getf (cdr spec) :srcfile))))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-probe-samples-have-build-config ()
  "各サンプルに .xyzzy.d/build.l がある (build capability の対象)"
  (mapcar #'(lambda (spec)
	      (file-exist-p
	       (dx-join (dx-test-samples-root)
			(getf (cdr spec) :subdir)
			".xyzzy.d/build.l")))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-probe-fixtures-exist ()
  "fixture を持つと宣言した言語には fixture ファイルがある"
  (mapcar #'(lambda (spec)
	      (let ((f (getf (cdr spec) :fixture)))
		(or (null f)
		    (file-exist-p
		     (dx-join (dx-test-samples-root) ".." "fixtures" f)))))
	  *dx-langs*)
  => (t t t t t t t t t t))

(deftest dx-fixture-substitutes-file ()
  "@FILE@ がソースの絶対パスに置き換わる"
  (let* ((spec (dx-test-spec 'python))
	 (src (dx-join (dx-test-samples-root) "python" "hello.py"))
	 (text (dx-fixture-text spec src)))
    (and (string-match (dx-file src) text)
	 (not (string-match "@FILE@" text))))
  => t)

;;; ------------------------------------------------------------------
;;; error-jump: フィクスチャをパーサに通した着地点
;;;
;;; 期待はすべて pass。着地しない、または違う行に着地するならパーサの
;;; 退行なので赤くする。clojure は以前ドライブレター付きパスを拾えなかったが、
;;; #450 でドライブレターだけ許す regexp になったので、colon の有無で期待を
;;; 分ける必要はない (両方の形は errors-tests.l の error-format-clojure-*
;;; でも固定している)。

(defparameter *dx-error-jump-expectations*
  '((java       . pass)
    (kotlin     . pass)
    (scheme     . pass)
    (clojure    . pass)
    (rust       . pass)
    (typescript . pass)
    (php        . pass)
    (ruby       . pass)
    (python     . pass)))

(deftest dx-error-jump-landing ()
  "フィクスチャ出力からの着地が言語ごとの期待と一致する。
戻り値は (lang 実測 期待) の不一致リストで、空なら全件一致。"
  (remove nil
	  (mapcar
	   #'(lambda (cell)
	       (let* ((lang (car cell))
		      (spec (dx-test-spec lang))
		      (src (dx-join (dx-test-samples-root)
				    (getf (cdr spec) :subdir)
				    (getf (cdr spec) :srcfile)))
		      (text (dx-fixture-text spec src))
		      (landing (and text (dx-parse-error-text text))))
		 (let ((actual (cond ((null landing) 'no-parse)
				     ((eql (cadr landing) (getf (cdr spec) :expect-line)) 'pass)
				     (t 'wrong-line))))
		   (unless (eq actual (cdr cell))
		     (list lang actual (cdr cell))))))
	   *dx-error-jump-expectations*))
  => nil)

;;; ------------------------------------------------------------------
;;; 小道具の単体

(deftest dx-join-uses-forward-slashes ()
  (dx-join "a/b" "c" "d.txt")
  => "a/b/c/d.txt")

(deftest dx-file-normalizes-backslashes ()
  (dx-file "C:\\Users\\x\\y.java")
  => "C:/Users/x/y.java")

(deftest dx-call-process-capture-collects-output ()
  "probe の出力捕捉は call-process のバッファ捕捉経由で読める"
  (multiple-value-bind (rc out)
      (dx-call-process-capture
       (if (featurep :unix)
	   "echo dx-capture-ok"
	 "cmd.exe /c echo dx-capture-ok"))
    (list rc (and (string-match "dx-capture-ok" out) t)))
  => (0 t))

(deftest dx-probe-build-resolves-config ()
  "java サンプルで build.l の mvn compile が解決できる"
  (project-default-build-command
   (dx-join (dx-test-samples-root) "java"))
  => "mvn compile")
