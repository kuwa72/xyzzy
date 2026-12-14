#include "stdafx.h"
#include "ed.h"
#include "Window.h"
#include "dyn-handle.h"
#include "sockinet.h"
#include "byte-stream.h"
#include "mainframe.h"
#include "term.h"

#include <vector>

static int
lisp_string_ieq_ascii (lisp s, const char *ascii)
{
  size_t l = strlen (ascii);
  if (xstring_length (s) != int (l))
    return 0;
  const ucs4_t *p = xstring_contents (s);
  for (size_t i = 0; i < l; i++)
    {
      unsigned a = p[i];
      unsigned b = (unsigned char)ascii[i];
      if (a >= 'A' && a <= 'Z')
        a += 'a' - 'A';
      if (b >= 'A' && b <= 'Z')
        b += 'a' - 'A';
      if (a != b)
        return 0;
    }
  return 1;
}

static int
environ_specified_ci (lisp lenv, const char *name)
{
  for (lisp le = lenv; consp (le); le = xcdr (le))
    {
      lisp x = xcar (le);
      if (consp (x) && stringp (xcar (x))
          && lisp_string_ieq_ascii (xcar (x), name))
        return 1;
    }
  return 0;
}

/* The environment block handed to CreateProcessW. It is UTF-16 throughout:
   an entry may hold a pathname, and the ANSI block this class used to build
   alongside was dead code that squeezed those through CP932. */
class EnvStrings
{
  wchar_t *e_env;
  wchar_t *e_buf;

  void set (wchar_t **, wchar_t **&, wchar_t *) const;
  wchar_t *set (wchar_t **, wchar_t **&, wchar_t *, lisp, lisp) const;
  static int __cdecl compare (const void *p1, const void *p2)
    {return _wcsicmp (*(wchar_t **)p1, *(wchar_t **)p2);}
public:
  EnvStrings () : e_env (0), e_buf (0) {}
  ~EnvStrings ()
    {
      xfree (e_buf);
      xfree (e_env);
    }
  void setup (lisp, int terminal_defaults = 0);
  const wchar_t *wstr () const {return e_env;}
};

void
EnvStrings::set (wchar_t **nb, wchar_t **&ne, wchar_t *b) const
{
  wchar_t *eq = b;
  if (*eq == L'=')
    eq++;
  eq = wcschr (eq, L'=');
  if (!eq)
    return;
  int l = eq - b + 1;
  for (; nb < ne; nb++)
    if (!_wcsnicmp (b, *nb, l))
      {
        *nb = b[l] ? b : (wchar_t *)L"";
        return;
      }
  if (b[l])
    *ne++ = b;
}

wchar_t *
EnvStrings::set (wchar_t **nb, wchar_t **&ne, wchar_t *b, lisp var, lisp val) const
{
  wchar_t *b0 = b;
  b = i2w (xstring_contents (var), xstring_length (var), b);
  *b++ = L'=';
  if (val == Qnil)
    *b++ = 0;
  else
    b = i2w (xstring_contents (val), xstring_length (val), b) + 1;
  set (nb, ne, b0);
  return b;
}

void
EnvStrings::setup (lisp lenv, int terminal_defaults)
{
  size_t n = 0, l = 0;
  for (lisp le = lenv; consp (le); le = xcdr (le), n++)
    {
      lisp x = xcar (le);
      check_cons (x);
      check_string (xcar (x));
      l += i2wl (xstring_contents (xcar (x)), xstring_length (xcar (x))) + 1;
      if (xcdr (x) != Qnil)
        {
          check_string (xcdr (x));
          l += i2wl (xstring_contents (xcdr (x)), xstring_length (xcdr (x)));
        }
    }

  /* The per-drive current directories, in the "=X:=X:\dir" form the C
     runtime uses. */
  for (int d = 0; d < 26; d++)
    {
      const wchar_t *dir = get_device_dir (d);
      size_t x = wcslen (dir);
      if (x > 3)
        {
          l += x + numberof (L"=X:=X:");
          n++;
        }
    }

  for (wchar_t **e = _wenviron; *e; e++, n++)
    ;
  if (terminal_defaults)
    n += 2;                     /* 使わなくても枠だけは安い */

  size_t lb = l * sizeof (wchar_t);
  lb = (lb + sizeof (wchar_t *) - 1) / sizeof (wchar_t *) * sizeof (wchar_t *);
  e_buf = (wchar_t *)xmalloc (lb + sizeof (wchar_t *) * n);
  wchar_t **nb = (wchar_t **)((char *)e_buf + lb);
  wchar_t **ne = nb;
  for (wchar_t **e = _wenviron; *e; e++, ne++)
    *ne = *e;

  wchar_t *b = e_buf;
  for (lisp le = lenv; consp (le); le = xcdr (le))
    {
      lisp x = xcar (le);
      b = set (nb, ne, b, xcar (x), xcdr (x));
    }

  /* xyzzy の端末エミュレータは xterm 系の 256 色 / truecolor を解釈する。
     親プロセスの TERM は外側の端末のものなので、ConPTY の子にはこちらを
     広告する。`:environ' で名前を挙げた場合 (nil で消す場合も) は利用者の
     指定を優先し、既定値を復活させない。static の文字列を指すので b は
     進めなくてよい。 */
  if (terminal_defaults)
    {
      if (!environ_specified_ci (lenv, "TERM"))
        set (nb, ne, (wchar_t *)L"TERM=xterm-256color");
      if (!environ_specified_ci (lenv, "COLORTERM"))
        set (nb, ne, (wchar_t *)L"COLORTERM=truecolor");
    }

  for (int d = 0; d < 26; d++)
    {
      const wchar_t *dir = get_device_dir (d);
      if (wcslen (dir) > 3)
        {
          wchar_t *b0 = b;
          b += xsnwprintf (b, wcslen (dir) + numberof (L"=X:=X:"),
                           L"=%c:=%c:%ls", 'A' + d, 'A' + d, dir) + 1;
          set (nb, ne, b0);
        }
    }

  qsort (nb, ne - nb, sizeof *nb, compare);

  l = 1;
  for (wchar_t **np = nb; np < ne; np++)
    if (**np)
      l += wcslen (*np) + 1;

  e_env = (wchar_t *)xmalloc (l * sizeof (wchar_t));
  wchar_t *p = e_env;
  for (wchar_t **np = nb; np < ne; np++)
    if (**np)
      p = wstpcpy (p, *np) + 1;
  *p = 0;
}

static void
path_arg (int no_std_handles, lisp lpath, wchar_t *path)
{
  if (no_std_handles)
    *path = 0;
  else if (stringp (lpath))
    pathname2wstr (lpath, path);
  else if (lpath == Qnil)
    wcscpy (path, L"nul");
  else
    *path = 0;
}

static void
open_for_read (dyn_handle &dh, const wchar_t *path, lisp lpath,
               SECURITY_ATTRIBUTES *sa)
{
  if (!*path)
    return;
  dh.fix (WINFS::CreateFile (path, GENERIC_READ,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, sa,
                             OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, 0));
  if (!dh.valid ())
    file_error (GetLastError (), lpath);
}

static void
open_for_write (dyn_handle &dh, const wchar_t *path, lisp lpath,
                SECURITY_ATTRIBUTES *sa)
{
  if (!*path)
    return;
  dh.fix (WINFS::CreateFile (path, GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, sa, CREATE_ALWAYS,
                             FILE_ATTRIBUTE_ARCHIVE | FILE_FLAG_SEQUENTIAL_SCAN, 0));
  if (dh.valid ())
    return;
  dh.fix (WINFS::CreateFile (path, GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, sa,
                             OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, 0));
  if (!dh.valid ())
    file_error (GetLastError (), lpath);
}

/* `call-process' のバッファ捕獲。子の出力をメモリへ汲むだけの小さい
   読み取りスレッドで、パイプがいっぱいでも子が止まらないようにする。
   バッファへのデコードと挿入は同期APIの呼び出しスレッドへ戻ってから行う。 */
struct call_process_pipe_capture
{
  dyn_handle read_side;
  dyn_handle write_side;
  dyn_handle thread;
  std::vector <u_char> bytes;
  DWORD read_error;

  call_process_pipe_capture () : read_error (0) {}

  static u_int WINAPI read_thread (void *p)
  {
    call_process_pipe_capture *capture = (call_process_pipe_capture *)p;
    u_char buf[4096];
    while (1)
      {
        DWORD nread;
        if (!ReadFile (capture->read_side, buf, sizeof buf, &nread, 0))
          {
            DWORD error = GetLastError ();
            if (error != ERROR_BROKEN_PIPE)
              capture->read_error = error;
            break;
          }
        if (!nread)
          break;
        try
          {
            capture->bytes.insert (capture->bytes.end (), buf, buf + nread);
          }
        catch (...)
          {
            capture->read_error = ERROR_NOT_ENOUGH_MEMORY;
            break;
          }
      }
    return 0;
  }

  void create (SECURITY_ATTRIBUTES *sa)
  {
    if (!pipe (read_side, write_side, sa, 0))
      file_error (GetLastError ());
    /* 親が読む側まで子へ継がせない。これが残っていると、子が孫プロセスを
       残して exit したときに EOF が来ず、捕獲側がいつまでも待つ。 */
    if (!SetHandleInformation (read_side, HANDLE_FLAG_INHERIT, 0))
      file_error (GetLastError ());
  }

  int start ()
  {
    u_int thread_id;
    HANDLE h = HANDLE (_beginthreadex (0, 0, read_thread, this, 0, &thread_id));
    if (!h)
      return 0;
    thread.fix (h);
    return 1;
  }

  /* 親側の書き込み口を閉じる。子が持つ写りだけを残す。 */
  void close_parent_write ()
  {
    write_side.close ();
  }

  /* 読み取りスレッドの終了を待ってからオブジェクトを畳む。スレッドが
     bytes / handles を触っている間にスタックオブジェクトを壊さないため。 */
  void finish ()
  {
    close_parent_write ();
    if (thread.valid ())
      {
        WaitForSingleObject (thread, INFINITE);
        thread.close ();
      }
    read_side.close ();
  }
};

static int
show_window_parameter (lisp lshow, int defalt)
{
  if (lshow == Kshow)
    return SW_SHOWNORMAL;
  else if (lshow == Kno_active)
    return SW_SHOWNA;
  else if (lshow == Kmaximize)
    return SW_SHOWMAXIMIZED;
  else if (lshow == Khide)
    return SW_HIDE;
  else if (lshow == Kminimize)
    return SW_SHOWMINNOACTIVE;
  else
    return defalt;
}

lisp
Fcall_process (lisp cmd, lisp keys)
{
  check_string (cmd);

  EnvStrings env;
  env.setup (find_keyword (Kenviron, keys));

  /* Phase 3: ucs4 → UTF-16. */
  wchar_t *cmdline_w = (wchar_t *)alloca (i2wl (cmd) * sizeof (wchar_t));
  i2w (cmd, (ucs2_t *)cmdline_w);

  int no_std_handles = find_keyword_bool (Kno_std_handles, keys);

  lisp lstdin = find_keyword (Kinput, keys);
  lisp lstdout = find_keyword (Koutput, keys);
  lisp lstderr = find_keyword (Kerror, keys, 0);
  if (!lstderr)
    lstderr = lstdout;
  wchar_t infile[PATH_MAX + 1], outfile[PATH_MAX + 1], errfile[PATH_MAX + 1];
  path_arg (no_std_handles, lstdin, infile);
  path_arg (no_std_handles, lstdout, outfile);
  path_arg (no_std_handles, lstderr, errfile);

  lisp exec_dir = find_keyword (Kexec_directory, keys);
  if (exec_dir == Qnil)
    exec_dir = selected_buffer ()->ldirectory;
  wchar_t dir_w[PATH_MAX + 1];
  pathname2wstr (exec_dir, dir_w);
  map_sl_to_backsl (dir_w);

  lisp lshow = find_keyword (Kshow, keys);
  int show = show_window_parameter (lshow, SW_SHOWNORMAL);

  lisp wait = find_keyword (Kwait, keys);
  if (wait != Qnil && !realp (wait))
    wait = Qt;

  /* バッファ捕獲は戻るまでに挿入する同期APIなので、子の終了を待つことが
     意味の一部である。`:wait' がなくても待つ (これまではバッファを渡しても
     パイプすら作られず、捕獲は成立していなかった)。 */
  int capture_stdout = !no_std_handles && bufferp (lstdout);
  int capture_stderr = (!no_std_handles && lstdout != lstderr
                        && bufferp (lstderr));
  int capture_output = capture_stdout || capture_stderr;
  if (capture_output)
    wait = Qt;

  SECURITY_ATTRIBUTES sa;
  sa.nLength = sizeof sa;
  sa.lpSecurityDescriptor = 0;
  sa.bInheritHandle = 1;

  dyn_handle hin, hout, herr;
  open_for_read (hin, infile, lstdin, &sa);
  open_for_write (hout, outfile, lstdout, &sa);
  if (lstdout != lstderr)
    open_for_write (herr, errfile, lstderr, &sa);

  call_process_pipe_capture stdout_capture, stderr_capture;
  if (capture_stdout)
    stdout_capture.create (&sa);
  if (capture_stderr)
    stderr_capture.create (&sa);

  STARTUPINFOW si;
  memset (&si, 0, sizeof si);
  si.cb = sizeof si;
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = show;
  if (!no_std_handles)
    {
      si.dwFlags |= STARTF_USESTDHANDLES;
      si.hStdInput = hin.valid () ? (HANDLE)hin : GetStdHandle (STD_INPUT_HANDLE);
      si.hStdOutput = (capture_stdout
                       ? (HANDLE)stdout_capture.write_side
                       : hout.valid () ? (HANDLE)hout : GetStdHandle (STD_OUTPUT_HANDLE));
      si.hStdError = (lstdout != lstderr
                      ? capture_stderr
                        ? (HANDLE)stderr_capture.write_side
                        : herr.valid () ? (HANDLE)herr : GetStdHandle (STD_ERROR_HANDLE)
                      : capture_stdout
                        ? (HANDLE)stdout_capture.write_side
                        : hout.valid () ? (HANDLE)hout : GetStdHandle (STD_ERROR_HANDLE));
    }

  if (capture_stdout && !stdout_capture.start ())
    {
      stderr_capture.finish ();
      stdout_capture.finish ();
      FEsimple_error (Ecreate_thread_failed);
    }
  if (capture_stderr && !stderr_capture.start ())
    {
      stdout_capture.finish ();
      stderr_capture.finish ();
      FEsimple_error (Ecreate_thread_failed);
    }

  WINFS::SetCurrentDirectory (dir_w);

  PROCESS_INFORMATION pi;
  int result = CreateProcessW (0, cmdline_w, 0, 0, !no_std_handles,
                               (CREATE_DEFAULT_ERROR_MODE
                                /*| CREATE_NEW_PROCESS_GROUP*/
                                | CREATE_UNICODE_ENVIRONMENT
                                | NORMAL_PRIORITY_CLASS),
                               (void *)env.wstr (), dir_w, &si, &pi);
  int error = GetLastError ();

  /* 親の写りは起動の成否に関係なくすぐ閉じる。成功時は子の写りだけが
     残り、失敗時はこれで読み取りスレッドへ EOF が届く。 */
  if (capture_stdout)
    stdout_capture.close_parent_write ();
  if (capture_stderr)
    stderr_capture.close_parent_write ();

  pathname2wstr (xsymbol_value (Qdefault_dir), dir_w);
  WINFS::SetCurrentDirectory (dir_w);

  DWORD exit_code = 0;
  if (!result)
    {
      stdout_capture.finish ();
      stderr_capture.finish ();
      FEsimple_win32_error (error, cmd);
    }

  CloseHandle (pi.hThread);
  if (wait == Qt)
    {
      ucs4_t cc = 0;
      temporary_string tem (&cc, 0);
      Fsi_minibuffer_message (tem.string (), Qt);
      wait_process_terminate (pi.hProcess);
      GetExitCodeProcess (pi.hProcess, &exit_code);
      Fsi_minibuffer_message (Qnil, Qnil);
    }
  else if (wait != Qnil)
    {
      double w = coerce_to_double_float (wait);
      DWORD d = min (DWORD (w * 1000), 300000UL);
      if (d > 0)
        WaitForInputIdle (pi.hProcess, d);
    }

  if (capture_output)
    {
      /* EOF まで読み切ってから戻る。パイプはバッファではなくメモリへ
         汲まれているので、大きな出力でも子が書き込みで止まらない。 */
      stdout_capture.finish ();
      stderr_capture.finish ();
      if (capture_stdout && !stdout_capture.bytes.empty ())
        call_process_insert_output (lstdout, &stdout_capture.bytes[0],
                                    stdout_capture.bytes.size ());
      if (capture_stderr && !stderr_capture.bytes.empty ())
        call_process_insert_output (lstderr, &stderr_capture.bytes[0],
                                    stderr_capture.bytes.size ());
    }
  CloseHandle (pi.hProcess);

  return wait == Qt ? make_fixnum (exit_code) : Qt;
}

/* 共通部分は core の `ProcessBase' (src/core/process-base.h) にある。
   ここに残るのは Win32 の実体だけ: 読み取りスレッド、その排他、
   出力の溜め場。 */
class Process : public ProcessBase
{
protected:
  struct read_data
    {
      const ucs4_t *data;
      int size;
      int done;
    };

  xbuffered_read_stream *p_input_stream;
  StrBuf p_osbuf;
  CRITICAL_SECTION p_cri;
  int p_in_send_string;
  int p_pending;

  Process (Buffer *bp, lisp pl, lisp marker);
  virtual u_int read_process () = 0;

  static u_int WINAPI read_process (void *p)
    {return ((Process *)p)->read_process ();}

  void read_process_output ();
  void read_process_output (xbuffered_read_stream &, class process_output_stream &);
  void terminated (int);

  void notify_term () const
    {PostMessage (get_toplevel_window (), WM_PRIVATE_PROCESS_TERMINATE, 0, LPARAM (this));}

public:
  virtual ~Process ();
  virtual void wait_terminate () = 0;
  /* **名前を `_proc' に揃えた。** 元は `signal ()` / `kill ()` で、POSIX の
     `kill(2)` / `signal(3)` と衝突するのを避けて ncurses 側が `_proc' を
     付けていた。衝突しない方に合わせて基底 (ProcessBase) の virtual に
     している。 */
  virtual void signal_proc () = 0;
  virtual void kill_proc () = 0;
  virtual void send (const char *, int) const = 0;
  virtual void insert_process_output (void *);
  void flush_input ();
  void store_output (const ucs4_t *, int);
  virtual int readin (u_char *, int) = 0;

  /* `process-send-string' の前後。**Win32 だけが中身を持つ** (基底では
     何もしない)。別スレッドが読んでいる間に溜まった出力を、書き終わって
     から本体へ知らせる。 */
  virtual void begin_send_string () {p_in_send_string = 1;}
  virtual void end_send_string ()
    {
      p_in_send_string = 0;
      if (!p_pending)
        {
          EnterCriticalSection (&p_cri);
          int empty_p = p_osbuf.empty_p ();
          LeaveCriticalSection (&p_cri);
          if (!empty_p)
            {
              PostMessage (get_toplevel_window (), WM_PRIVATE_PROCESS_OUTPUT, 0, LPARAM (this));
              p_pending = 1;
            }
        }
    }
};

/* process_char_encoding と process_io_encoding は src/core/process-lisp.cc へ
   移した (端末側と 1 文字も違わなかった)。

   process_eol_code は**中身が違う**ので残る。**この関数がプラットフォームの
   違いそのもの**で、既定の改行コードが Win32 は CRLF、POSIX は LF になる。
   core から呼ばれるので static を外した (宣言は src/core/fns.h)。 */
eol_code
process_eol_code (lisp code)
{
  if (code == Qnil)
    return eol_crlf;
  int n = fixnum_value (code);
  if (!valid_eol_code_p (n) || n == eol_guess)
    n = eol_crlf;
  return eol_code (n);
}

Process::Process (Buffer *bp, lisp pl, lisp marker)
     : ProcessBase (bp, pl, marker), p_input_stream (0),
       p_in_send_string (0), p_pending (0)
{
  InitializeCriticalSection (&p_cri);
}

Process::~Process ()
{
  DeleteCriticalSection (&p_cri);
}

void
Process::terminated (int exit_code)
{
  xprocess_data (p_proc) = 0;
  xprocess_status (p_proc) = PS_EXIT;
  xprocess_exit_code (p_proc) = exit_code;

  delq (p_proc, &xsymbol_value (Vprocess_list));

  if (p_sentinel != Qnil)
    {
      try
        {
          dynamic_bind d (Vinhibit_quit, Qt);
          funcall_1 (p_sentinel, p_proc);
        }
      catch (nonlocal_jump &)
        {
        }
    }

  p_bufp->modify_mode_line ();
  for (Window *wp = app.active_frame.windows; wp; wp = wp->w_next)
    if (wp->w_bufp == p_bufp)
      {
        refresh_screen (0);
        g_frame.update_ui ();
        break;
      }
}

void
Process::insert_process_output (void *p)
{
  lisp lstring = 0;
  try
    {
      read_data *r = (read_data *)p;
      const ucs4_t *udata = nullptr;
      int size;
      if (r)
        {
          if (r->done)
            return;
          r->done = 1;
          if (p_in_send_string || !p_osbuf.empty_p ())
            {
              p_osbuf.add (r->data, r->size);
              return;
            }
          udata = r->data;
          size = r->size;
        }
      else
        {
          p_pending = 0;
          if (p_osbuf.empty_p ())
            return;

          EnterCriticalSection (&p_cri);
          try
            {
              lstring = p_osbuf.make_string ();
            }
          catch (nonlocal_jump &)
            {
            }
          p_osbuf.empty ();
          LeaveCriticalSection (&p_cri);

          if (!lstring)
            return;
          udata = xstring_contents (lstring);
          size = xstring_length (lstring);
        }

      if (p_filter != Qnil)
        {
          dynamic_bind d (Vinhibit_quit, Qt);
          lisp s = lstring ? lstring : make_string (udata, size);
          lstring = 0;
          funcall_2 (p_filter, p_proc, s);
        }
      else
        {
          Window *wp = selected_window ();
          if (xmarker_point (p_marker) == NO_MARK_SET)
            xmarker_point (p_marker) = p_bufp->b_contents.p2;
          int goto_tail = (wp->w_bufp == p_bufp
                           && wp->w_point.p_point == xmarker_point (p_marker));
          Point point;
          p_bufp->set_point (point, xmarker_point (p_marker));
          p_bufp->check_read_only ();
          p_bufp->insert_chars (point, udata, size);
          xmarker_point (p_marker) += size;
          if (goto_tail)
            p_bufp->goto_char (wp->w_point, xmarker_point (p_marker));
          int f = 0;
          for (wp = app.active_frame.windows; wp; wp = wp->w_next)
            if (wp->w_bufp == p_bufp)
              {
                wp->w_disp_flags |= Window::WDF_REFRAME_SCROLL;
                f = 1;
              }
          if (f)
            refresh_screen (0);
        }
    }
  catch (nonlocal_jump &)
    {
    }

  if (lstring)
    destruct_string (lstring);
}

static int
good_process_p (const Process *pr)
{
  for (lisp p = xsymbol_value (Vprocess_list); consp (p); p = xcdr (p))
    if (xprocess_data (xcar (p)) == pr)
      return 1;
  return 0;
}

void
read_process_output (WPARAM wparam, LPARAM lparam)
{
  if (good_process_p ((Process *)lparam))
    ((Process *)lparam)->insert_process_output ((void *)wparam);
}

void
Process::store_output (const ucs4_t *w, int l)
{
  if (!l)
    return;

  EnterCriticalSection (&p_cri);
  if (p_osbuf.empty_p ())
    {
      LeaveCriticalSection (&p_cri);

      read_data r;
      r.data = w;
      r.size = l;
      r.done = 0;
      DWORD_PTR result;

      do
        if (SendMessageTimeout (get_toplevel_window (), WM_PRIVATE_PROCESS_OUTPUT,
                                WPARAM (&r), LPARAM (this),
                                SMTO_NORMAL, 1000, &result)
            || !IsWindow (get_toplevel_window ())
            || r.done)
          return;
      while (!p_in_send_string);

      EnterCriticalSection (&p_cri);
    }

  try
    {
      p_osbuf.add (w, l);
    }
  catch (nonlocal_jump &)
    {
    }
  LeaveCriticalSection (&p_cri);
}

class process_output_stream: public Char_output_wstream
{
  Process &p_proc;
  virtual void swrite (const ucs4_t *w, int l)
    {p_proc.store_output (w, l);}
public:
  process_output_stream (Process &proc) : p_proc (proc) {}
};

class process_input_stream: public byte_input_stream
{
  Process &p_proc;
  Char_output_stream &p_os;
  u_char p_buf[1024];
  int p_eofp;
  virtual int refill ()
    {
      if (p_eofp)
        return eof;

      p_os.flush (0);
      p_proc.flush_input ();

      int l;
      do
        {
          l = p_proc.readin (p_buf, sizeof p_buf);
          if (!l)
            {
              p_eofp = 1;
              break;
            }
          switch (p_proc.eolcode ())
            {
            case eol_crlf:
              {
                u_char *d = p_buf, *s = p_buf, *const se = s + l;
                for (; s < se; s++)
                  if (*s != '\r')
                    *d++ = *s;
                l = d - p_buf;
                break;
              }

            case eol_cr:
              {
                for (u_char *s = p_buf, *const se = s + l; s < se; s++)
                  if (*s == '\r')
                    *s = '\n';
                break;
              }
            }
        }
      while (!l);
      int c = setbuf (p_buf, p_buf + l);
      if (!p_proc.incode_modified_p ())
        return c;
      putback (c);
      return eof;
    }
public:
  process_input_stream (Process &proc, Char_output_stream &os)
       : p_proc (proc), p_os (os), p_eofp (0) {}
  int eofp () const {return p_eofp;}
};

void
Process::flush_input ()
{
  if (p_input_stream)
    {
      int l;
      const ucs4_t *b;
      p_input_stream->flush (b, l);
      if (l)
        store_output (b, l);
    }
}

void
Process::read_process_output (xbuffered_read_stream &is, process_output_stream &os)
{
  p_input_stream = &is;
  int c;
  while ((c = is.get ()) != xstream::eof)
    os.put (c);
  os.flush (1);
  p_input_stream = 0;
}

void
Process::read_process_output ()
{
  process_output_stream os (*this);
  process_input_stream is (*this, os);
  while (!is.eofp ())
    {
      p_last_incode = xprocess_incode (p_proc);
      encoding_input_stream_helper s (p_last_incode, is);
      read_process_output ((xbuffered_read_stream &)s, os);
    }
  os.flush (1);
}

class process_output_byte_stream: public byte_output_stream
{
  Process &p_proc;
  u_char p_buf[1024];
protected:
  virtual u_char *sflush (u_char *b, u_char *be, int)
    {
      p_proc.send ((char *)b, be - b);
      return b;
    }
public:
  process_output_byte_stream (Process &proc)
       : byte_output_stream (p_buf, p_buf + sizeof p_buf), p_proc (proc) {}
};


// ============================================================
// ConPTY support (Windows 10 1809+, runtime detection)
// All types/constants defined manually for XP-compatible SDK.
// ============================================================

// HPCON is void* (opaque handle)
typedef void *XHPCON;

typedef HRESULT (WINAPI *pfnCreatePseudoConsole)(COORD, HANDLE, HANDLE, DWORD, XHPCON *);
typedef void (WINAPI *pfnClosePseudoConsole)(XHPCON);
typedef HRESULT (WINAPI *pfnResizePseudoConsole)(XHPCON, COORD);
typedef BOOL (WINAPI *pfnInitializeProcThreadAttributeList)(
  LPPROC_THREAD_ATTRIBUTE_LIST, DWORD, DWORD, PSIZE_T);
typedef BOOL (WINAPI *pfnUpdateProcThreadAttribute)(
  LPPROC_THREAD_ATTRIBUTE_LIST, DWORD, DWORD_PTR, PVOID, SIZE_T, PVOID, PSIZE_T);
typedef void (WINAPI *pfnDeleteProcThreadAttributeList)(LPPROC_THREAD_ATTRIBUTE_LIST);

#ifndef PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE
#define PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE 0x00020016
#endif

#ifndef EXTENDED_STARTUPINFO_PRESENT
#define EXTENDED_STARTUPINFO_PRESENT 0x00080000
#endif

// STARTUPINFOEXW may not be available in old SDKs
struct MY_STARTUPINFOEXW {
  STARTUPINFOW StartupInfo;
  LPPROC_THREAD_ATTRIBUTE_LIST lpAttributeList;
};

static pfnCreatePseudoConsole pCreatePseudoConsole;
static pfnClosePseudoConsole pClosePseudoConsole;
static pfnResizePseudoConsole pResizePseudoConsole;
static pfnInitializeProcThreadAttributeList pInitializeProcThreadAttributeList;
static pfnUpdateProcThreadAttribute pUpdateProcThreadAttribute;
static pfnDeleteProcThreadAttributeList pDeleteProcThreadAttributeList;
static int g_conpty_checked;

static int
conpty_available ()
{
  if (!g_conpty_checked)
    {
      g_conpty_checked = 1;
      HMODULE hk = GetModuleHandleW (L"kernel32.dll");
      if (hk)
        {
          pCreatePseudoConsole = (pfnCreatePseudoConsole)
            GetProcAddress (hk, "CreatePseudoConsole");
          pClosePseudoConsole = (pfnClosePseudoConsole)
            GetProcAddress (hk, "ClosePseudoConsole");
          pResizePseudoConsole = (pfnResizePseudoConsole)
            GetProcAddress (hk, "ResizePseudoConsole");
          pInitializeProcThreadAttributeList = (pfnInitializeProcThreadAttributeList)
            GetProcAddress (hk, "InitializeProcThreadAttributeList");
          pUpdateProcThreadAttribute = (pfnUpdateProcThreadAttribute)
            GetProcAddress (hk, "UpdateProcThreadAttribute");
          pDeleteProcThreadAttributeList = (pfnDeleteProcThreadAttributeList)
            GetProcAddress (hk, "DeleteProcThreadAttributeList");
        }
    }
  return pCreatePseudoConsole && pClosePseudoConsole
         && pInitializeProcThreadAttributeList && pUpdateProcThreadAttribute;
}

class ConPtyProcess: public Process
{
  dyn_handle p_pipe_in;   // read from child
  dyn_handle p_pipe_out;  // write to child
  XHPCON p_hpc;
  dyn_handle p_process;
  dyn_handle p_read_thread;
  dyn_handle p_wait_thread;
  DWORD p_exit_code;
  Terminal *p_term;

  virtual u_int read_process ();
  u_int wait_process ();
  static u_int WINAPI wait_process (void *p)
    { return ((ConPtyProcess *)p)->wait_process (); }

public:
  ConPtyProcess (Buffer *bp, lisp pl, lisp marker)
    : Process (bp, pl, marker), p_hpc (0), p_exit_code (0), p_term (0) {}
  virtual ~ConPtyProcess ()
    {
      if (p_hpc)
        pClosePseudoConsole (p_hpc);
      /* p_term はバッファが持つ。子が終わっても画面を残すので、Process の
         寿命に合わせて捨てない。 */
    }
  void create (lisp command, lisp execdir, const wchar_t *env);
  virtual void wait_terminate ();
  virtual void signal_proc ()
    {
      // Send Ctrl+C via the pty
      char cc = 0x03;
      send (&cc, 1);
    }
  virtual void kill_proc ()
    {
      if (p_process.valid ())
        TerminateProcess (p_process, 2);
    }
  virtual void send (const char *s, int l) const
    {
      DWORD nwrite;
      WriteFile (p_pipe_out, s, l, &nwrite, 0);
    }
  virtual int readin (u_char *buf, int size);
  virtual void insert_process_output (void *);
  Terminal *term () const { return p_term; }
  XHPCON hpc () const { return p_hpc; }
};

void
ConPtyProcess::create (lisp command, lisp execdir, const wchar_t *env)
{
  wchar_t dir_w[PATH_MAX + 1];
  pathname2wstr (execdir, dir_w);
  map_sl_to_backsl (dir_w, (int)wcslen (dir_w));

  // Create pipes for ConPTY
  HANDLE pipe_pty_in, pipe_pty_out;  // pty side
  HANDLE pipe_our_in, pipe_our_out;  // our side

  if (!CreatePipe (&pipe_pty_in, &pipe_our_out, NULL, 0))
    file_error (GetLastError ());
  if (!CreatePipe (&pipe_our_in, &pipe_pty_out, NULL, 0))
    {
      CloseHandle (pipe_pty_in);
      CloseHandle (pipe_our_out);
      file_error (GetLastError ());
    }

  COORD size;
  size.X = 80;
  size.Y = 24;

  // Use actual window size if buffer is displayed
  for (Window *w = app.active_frame.windows; w; w = w->w_next)
    if (w->w_bufp == p_bufp && w->w_ech.cx > 0 && w->w_ech.cy > 0)
      {
        size.X = (SHORT)w->w_ech.cx;
        size.Y = (SHORT)w->w_ech.cy;
        break;
      }

  HRESULT hr = pCreatePseudoConsole (size, pipe_pty_in, pipe_pty_out, 0, &p_hpc);
  CloseHandle (pipe_pty_in);
  CloseHandle (pipe_pty_out);
  if (FAILED (hr))
    {
      CloseHandle (pipe_our_in);
      CloseHandle (pipe_our_out);
      file_error (GetLastError ());
    }

  p_pipe_in.fix (pipe_our_in);
  p_pipe_out.fix (pipe_our_out);

  // Set up STARTUPINFOEX with pseudo console attribute
  SIZE_T attr_size = 0;
  pInitializeProcThreadAttributeList (NULL, 1, 0, &attr_size);
  LPPROC_THREAD_ATTRIBUTE_LIST attr_list =
    (LPPROC_THREAD_ATTRIBUTE_LIST)alloca (attr_size);
  if (!pInitializeProcThreadAttributeList (attr_list, 1, 0, &attr_size)
      || !pUpdateProcThreadAttribute (attr_list, 0,
                                      PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                                      p_hpc, sizeof (XHPCON), NULL, NULL))
    file_error (GetLastError ());

  MY_STARTUPINFOEXW siex;
  ZeroMemory (&siex, sizeof siex);
  siex.StartupInfo.cb = sizeof siex;
  siex.lpAttributeList = attr_list;
  /* xyzzy 自身の stdin/stdout/stderr がリダイレクトされていても、それを
     ConPTY の子へ引き継がせない。引き継ぐと子の出力は pty を通らず親の
     stdout へ出て、端末画面には初期化シーケンスだけが残る (xyzzy-batch
     をパイプ越しに動かしたときに実際に起きる)。ハンドル値 0 を指定する
     のは node-pty 等と同じで、子には pseudoconsole 側の標準ハンドルを
     作らせる。 */
  siex.StartupInfo.dwFlags |= STARTF_USESTDHANDLES;
  siex.StartupInfo.hStdInput = 0;
  siex.StartupInfo.hStdOutput = 0;
  siex.StartupInfo.hStdError = 0;

  /* Phase 3: ucs4 command → UTF-16 cmdline buffer. */
  wchar_t *cmdline_w = (wchar_t *)alloca (i2wl (command) * sizeof (wchar_t));
  i2w (command, (ucs2_t *)cmdline_w);

  PROCESS_INFORMATION pi;
  BOOL result = CreateProcessW (NULL, cmdline_w, NULL, NULL, FALSE,
                                EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                                (void *)env,
                                *dir_w ? dir_w : NULL,
                                &siex.StartupInfo, &pi);
  if (pDeleteProcThreadAttributeList)
    pDeleteProcThreadAttributeList (attr_list);

  if (!result)
    {
      int err = GetLastError ();
      pClosePseudoConsole (p_hpc);
      p_hpc = 0;
      file_error (err);
    }

  CloseHandle (pi.hThread);
  p_process.fix (pi.hProcess);

  // Create terminal emulator.  The buffer owns it so the final screen remains
  // reviewable after the child process and this Process object are gone.
  p_term = new Terminal (size.Y, size.X);
  replace_buffer_terminal (p_bufp, p_term);

  // Disable fold-width — terminal handles wrapping
  p_bufp->b_fold_columns = Buffer::FOLD_NONE;
  p_bufp->fold_width_modified ();

  // Start reader and waiter threads
  u_int tid;
  HANDLE hread = (HANDLE)_beginthreadex (0, 0, Process::read_process, this,
                                          CREATE_SUSPENDED, &tid);
  HANDLE hwait = (HANDLE)_beginthreadex (0, 0, ConPtyProcess::wait_process, this,
                                          CREATE_SUSPENDED, &tid);
  p_read_thread.fix (hread);
  p_wait_thread.fix (hwait);
  ResumeThread (hread);
  ResumeThread (hwait);
}

int
ConPtyProcess::readin (u_char *buf, int size)
{
  DWORD nread;
  if (!ReadFile (p_pipe_in, buf, size, &nread, 0) || !nread)
    return 0;
  return (int)nread;
}

/* OSC 52 (クリップボード書き込み)。読み出しは実装していない (term.h 参照:
   盗聴に使われうる)。pcpd は "Pc;Pd" (Pd は base64)。Pc (選択バッファの
   種類) は問わず、常にシステムクリップボードへ書く — Windows には
   selection という概念自体が無いので他に選びようがない。

   クリップボード API (OpenClipboard 等) はメッセージキューを持つスレッド
   から呼ぶ必要があるので、ConPTY の読み取りスレッドではなく GUI スレッド
   (insert_process_output) から呼ぶこと。 */
static void
set_clipboard_from_osc52 (const char *pcpd)
{
  const char *pd = strchr (pcpd, ';');
  pd = pd ? pd + 1 : pcpd;
  int pdlen = int (strlen (pd));
  if (!pdlen)
    return;

  u_char *raw = new u_char[pdlen];  // decode 後は元の 3/4 以下に収まる
  int rawlen = 0;
  int acc = 0, bits = 0;
  for (int i = 0; i < pdlen && pd[i] != '='; i++)
    {
      int v = base64_decode ((u_char)pd[i]);
      if (v >= 64)
        continue;  // 改行等、base64 アルファベット以外は読み飛ばす
      acc = (acc << 6) | v;
      bits += 6;
      if (bits >= 8)
        {
          bits -= 8;
          raw[rawlen++] = u_char ((acc >> bits) & 0xff);
        }
    }

  if (rawlen)
    {
      /* OSC 52 の payload は UTF-8 という約束。CF_UNICODETEXT にするため
         UTF-16 へ変換する。 */
      int wlen = MultiByteToWideChar (CP_UTF8, 0, (char *)raw, rawlen, 0, 0);
      if (wlen > 0)
        {
          HGLOBAL hmem = GlobalAlloc (GMEM_MOVEABLE, (wlen + 1) * sizeof (WCHAR));
          if (hmem)
            {
              WCHAR *wbuf = (WCHAR *)GlobalLock (hmem);
              MultiByteToWideChar (CP_UTF8, 0, (char *)raw, rawlen, wbuf, wlen);
              wbuf[wlen] = 0;
              GlobalUnlock (hmem);
              if (OpenClipboard (get_toplevel_window ()))
                {
                  EmptyClipboard ();
                  SetClipboardData (CF_UNICODETEXT, hmem);
                  CloseClipboard ();
                }
              else
                GlobalFree (hmem);
            }
        }
    }
  delete[] raw;
}

static CRITICAL_SECTION term_cs;
static class term_cs_init
{
public:
  term_cs_init () { InitializeCriticalSection (&term_cs); }
} term_cs_init_instance;

void
terminal_lock ()
{
  EnterCriticalSection (&term_cs);
}

void
terminal_unlock ()
{
  LeaveCriticalSection (&term_cs);
}

u_int
ConPtyProcess::read_process ()
{
  if (!p_process.valid ())
    return 0;

  // Read raw bytes from pty, feed to terminal emulator.
  // sync_to_buffer is called on the GUI thread via insert_process_output.
  u_char buf[4096];
  while (1)
    {
      int n = readin (buf, sizeof buf);
      if (!n)
        break;

      if (p_term)
        {
          terminal_lock ();
          p_term->feed (buf, n);
          if (!p_pending)
            {
              PostMessage (get_toplevel_window (), WM_PRIVATE_PROCESS_OUTPUT, 0, LPARAM (this));
              p_pending = 1;
            }
          terminal_unlock ();
          /* feed() の中で DSR / DA の応答が積まれていたら pty へ返す。
             返さないと、位置を問い合わせてから描画する TUI が待たされる。 */
          if (p_term->reply_len ())
            {
              send (p_term->reply_data (), p_term->reply_len ());
              p_term->reply_clear ();
            }
        }
    }
  return 0;
}

// Called on GUI thread when WM_PRIVATE_PROCESS_OUTPUT arrives
void
ConPtyProcess::insert_process_output (void *)
{
  if (!p_term)
    {
      p_pending = 0;
      return;
    }

  terminal_lock ();
  p_pending = 0;

  if (p_term->clipboard_pending ())
    {
      set_clipboard_from_osc52 (p_term->clipboard_raw ());
      p_term->clipboard_clear ();
    }

  int dirty = p_term->dirty ();
  terminal_unlock ();

  if (!dirty)
    return;

  // Direct GDI rendering: paint_terminal reads TermCell directly,
  // no need for sync_to_buffer.
  for (Window *w = app.active_frame.windows; w; w = w->w_next)
    if (w->w_bufp == p_bufp)
      {
        /* マウス選択は格子の座標で持っているので、画面が動いたら指して
           いる文字が変わる。出力が来たら解除する。 */
        w->terminal_clear_selection ();
        w->w_disp_flags |= Window::WDF_WINDOW;
      }

  refresh_screen (0);
}

u_int
ConPtyProcess::wait_process ()
{
  if (!p_process.valid ())
    return 0;
  WaitForSingleObject (p_process, INFINITE);
  if (!GetExitCodeProcess (p_process, &p_exit_code))
    p_exit_code = (DWORD)-1;
  p_process.close ();
  // Close pseudo console so ReadFile in reader thread unblocks
  if (p_hpc && pClosePseudoConsole)
    {
      pClosePseudoConsole (p_hpc);
      p_hpc = 0;
    }
  WaitForSingleObject (p_read_thread, INFINITE);
  notify_term ();
  return 0;
}

void
ConPtyProcess::wait_terminate ()
{
  if (p_read_thread.valid ())
    WaitForSingleObject (p_read_thread, INFINITE);
  if (p_wait_thread.valid ())
    WaitForSingleObject (p_wait_thread, INFINITE);
  terminated (p_exit_code);
}

class NormalProcess: public Process
{
protected:
  dyn_handle p_in;
  dyn_handle p_out;
  dyn_handle p_event;
  dyn_handle p_process;
  dyn_handle p_read_thread;
  dyn_handle p_wait_thread;
  DWORD p_process_id;
  DWORD p_exit_code;

  virtual u_int read_process ();

  u_int wait_process ();
  static u_int WINAPI wait_process (void *p)
    {return ((NormalProcess *)p)->wait_process ();}
  void signal_nt ()
    {
      if (!SetEvent (p_event))
        FEsimple_win32_error (GetLastError ());
    }
  void signal_win95 ();

  struct dos_prompt
    {
      HWND hwnd;
      DWORD pid;
    };
  static BOOL CALLBACK find_tty (HWND, LPARAM);

public:
  NormalProcess (Buffer *bp, lisp pl, lisp marker) : Process (bp, pl, marker) {}
  virtual ~NormalProcess () {}
  virtual void wait_terminate ();
  virtual void signal_proc ()
    {
      if (sysdep.WinNTp ())
        signal_nt ();
      else
        signal_win95 ();
    }
  virtual void kill_proc ()
    {
      if (!TerminateProcess (p_process, 2))
        FEsimple_win32_error (GetLastError ());
    }
  virtual void send (const char *s, int l) const
    {
      DWORD nwrite;
      if (!WriteFile (p_out, s, l, &nwrite, 0))
        file_error (GetLastError ());
    }
  void create (lisp, lisp, const wchar_t *, int);
  virtual int readin (u_char *, int);
};

int
NormalProcess::readin (u_char *buf, int size)
{
  u_char *b = buf, *be = buf + size;
  DWORD avail;

  int wait = 5;
  while (1)
    {
      if (!PeekNamedPipe (p_in, 0, 0, 0, &avail, 0))
        return 0;
      if (avail)
        break;
      if (!p_process.valid ())
        return 0;
      Sleep (wait);
      if (wait < 100)
        wait += 5;
    }

  int i = 0;
  while (1)
    {
      DWORD nread;
      if (!ReadFile (p_in, b, be - b, &nread, 0) || !nread)
        break;
      b += nread;
      if (++i >= 10 || b - buf >= size / 2)
        break;
      Sleep (5);
      if (!PeekNamedPipe (p_in, 0, 0, 0, &avail, 0) || !avail)
        break;
    }
  return b - buf;
}

u_int
NormalProcess::read_process ()
{
  if (!p_process.valid ())
    return 0;
  read_process_output ();
  return 0;
}

u_int
NormalProcess::wait_process ()
{
  if (!p_process.valid ())
    return 0;

  WaitForSingleObject (p_process, INFINITE);
  if (!GetExitCodeProcess (p_process, &p_exit_code))
    p_exit_code = DWORD (-1);
  p_process.close ();

  WaitForSingleObject (p_read_thread, INFINITE);

  notify_term ();
  return 0;
}

BOOL CALLBACK
NormalProcess::find_tty (HWND hwnd, LPARAM arg)
{
  DWORD pid;
  GetWindowThreadProcessId (hwnd, &pid);
  if (pid != ((dos_prompt *)arg)->pid)
    return 1;
  char name[32];
  if (!GetClassNameA (hwnd, name, sizeof name)
      || lstrcmpA (name, "tty"))
    return 1;
  ((dos_prompt *)arg)->hwnd = hwnd;
  return 0;
}

void
NormalProcess::signal_win95 ()
{
  dos_prompt tty;
  tty.hwnd = 0;
  tty.pid = p_process_id;
  EnumWindows (find_tty, LPARAM (&tty));
  if (!tty.hwnd)
    return;

  SuspendThread (p_read_thread);

  UINT c = MapVirtualKey ('C', 0);
  UINT ctrl = MapVirtualKey (VK_CONTROL, 0);
  ShowWindow (tty.hwnd, SW_RESTORE);
  ForceSetForegroundWindow (tty.hwnd);
  keybd_event (VK_CONTROL, ctrl, 0, 0);
  keybd_event ('C', c, 0, 0);
  keybd_event ('C', c, KEYEVENTF_KEYUP, 0);
  keybd_event (VK_CONTROL, ctrl, KEYEVENTF_KEYUP, 0);

  ResumeThread (p_read_thread);
  Sleep (100);
  ShowWindow (tty.hwnd, SW_MINIMIZE);
}

void
NormalProcess::create (lisp command, lisp execdir, const wchar_t *env, int show)
{
  wchar_t dir_w[PATH_MAX + 1];
  pathname2wstr (execdir, dir_w);
  map_sl_to_backsl (dir_w);

  SECURITY_ATTRIBUTES sa;
  sa.nLength = sizeof sa;
  sa.lpSecurityDescriptor = 0;
  sa.bInheritHandle = 1;

  dyn_handle opipe_r, opipe_w;
  if (!pipe (opipe_r, opipe_w, &sa, 0))
    file_error (GetLastError ());

  dyn_handle ipipe_r, ipipe_w;
  if (!pipe (ipipe_r, ipipe_w, &sa, 0))
    file_error (GetLastError ());

  dyn_handle d (ipipe_w);
  if (!d.valid ())
    file_error (GetLastError ());
  CloseHandle (ipipe_w.unfix ());
  ipipe_w.fix (d.unfix ());

  dyn_handle event (CreateEvent (&sa, 0, 0, 0));
  if (!event.valid ())
    file_error (GetLastError ());

  /* Phase 3: ucs4 → UTF-16 で prefix の後に追記。 */
  wchar_t *cmdline_w = (wchar_t *)alloca ((64 + i2wl (command)) * sizeof (wchar_t));
  int pfx = swprintf (cmdline_w, 64, L"xyzzyenv -s%u %u ", show, (ULONG_PTR)HANDLE (event));
  i2w (command, (ucs2_t *)(cmdline_w + pfx));

  u_int thread_id;
  HANDLE hread_thread = HANDLE (_beginthreadex (0, 0, Process::read_process, this,
                                                CREATE_SUSPENDED, &thread_id));
  if (!hread_thread)
    FEsimple_error (Ecreate_thread_failed);

  HANDLE hwait_thread = HANDLE (_beginthreadex (0, 0, wait_process, this,
                                                CREATE_SUSPENDED, &thread_id));
  if (!hwait_thread)
    {
      ResumeThread (hread_thread);
      WaitForSingleObject (hread_thread, INFINITE);
      FEsimple_error (Ecreate_thread_failed);
    }

  lisp lxshow = symbol_value (Vxyzzyenv_show_flag, selected_buffer ());
  int xshow = show_window_parameter (lxshow, SW_SHOWMINNOACTIVE);

  STARTUPINFOW si;
  memset (&si, 0, sizeof si);
  si.cb = sizeof si;
  si.dwFlags = STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES;
  si.wShowWindow = xshow;
  si.hStdInput = ipipe_r;
  si.hStdOutput = opipe_w;
  si.hStdError = opipe_w;

  WINFS::SetCurrentDirectory (dir_w);

  PROCESS_INFORMATION pi;
  int result = CreateProcessW (0, cmdline_w, 0, 0, 1,
                               (CREATE_NEW_PROCESS_GROUP
                                | CREATE_DEFAULT_ERROR_MODE
                                | CREATE_UNICODE_ENVIRONMENT
                                | NORMAL_PRIORITY_CLASS),
                               (void *)env, dir_w, &si, &pi);
  int error = GetLastError ();

  pathname2wstr (xsymbol_value (Qdefault_dir), dir_w);
  WINFS::SetCurrentDirectory (dir_w);

  p_in.fix (opipe_r.unfix ());
  p_out.fix (ipipe_w.unfix ());
  p_event.fix (event.unfix ());
  if (result)
    {
      CloseHandle (pi.hThread);
      p_process.fix (pi.hProcess);
      p_process_id = pi.dwProcessId;
    }
  p_read_thread.fix (hread_thread);
  p_wait_thread.fix (hwait_thread);

  ResumeThread (hread_thread);
  ResumeThread (hwait_thread);
  if (!result)
    {
      WaitForSingleObject (hread_thread, INFINITE);
      WaitForSingleObject (hwait_thread, INFINITE);
      file_error (error, command);
    }
}

void
NormalProcess::wait_terminate ()
{
  WaitForSingleObject (p_wait_thread, INFINITE);
  terminated (p_exit_code);
}

void
wait_process_terminate (WPARAM wparam, LPARAM lparam)
{
  if (good_process_p ((Process *)lparam))
    {
      Process *pl = (Process *)lparam;
      pl->wait_terminate ();
      delete pl;
    }
}

lisp
Fmake_process (lisp command, lisp keys)
{
  check_string (command);

  lisp execdir = find_keyword (Kexec_directory, keys);
  if (execdir == Qnil)
    execdir = selected_buffer ()->ldirectory;

  Buffer *bp = Buffer::coerce_to_buffer (find_keyword (Koutput, keys));
  if (buffer_has_process (bp))
    FEsimple_error (Esubprocess_is_already_running);

  lisp incode, outcode;
  process_io_encoding (incode, outcode, keys);
  lisp x = find_keyword (Keol_code, keys, 0);
  if (!x)
    x = find_keyword (Knewline_code, keys);
  eol_code eol = process_eol_code (x);

  int use_conpty = (find_keyword (Kterminal, keys) != Qnil
                    && conpty_available ());

  EnvStrings env;
  env.setup (find_keyword (Kenviron, keys), use_conpty);

  lisp lshow = find_keyword (Kshow, keys);
  int show = show_window_parameter (lshow, SW_SHOWNORMAL);

  lisp process = make_process ();
  lisp pl = xcons (process, xsymbol_value (Vprocess_list));

  xprocess_buffer (process) = bp->lbp;
  xprocess_command (process) = command;
  xprocess_incode (process) = incode;
  xprocess_outcode (process) = outcode;
  xprocess_eol_code (process) = eol;

  /* 終わった端末の画面は残しておくが、同じバッファで次のプロセスを始めた
     ときは新しい出力の邪魔になるので畳む。ConPty なら create がすぐ新しい
     格子を置く。 */
  replace_buffer_terminal (bp, 0);

  /* **ConPty は頼まれたときだけ使う** (issue #250)。

     以前は使える環境では常に ConPty で、出力は端末エミュレータへ入って
     いた。すると**バッファにテキストが入らず `set-process-filter` も
     呼ばれない。** 端末が要るのは `M-x shell` のように画面を持つ子だけで、
     `execute-subprocess` や flymake のようにテキストが欲しい側は要らない。

     頼まれなければ ConPty より前からある生パイプの経路 (`NormalProcess`)
     を使う。**そちらはバッファへ挿入し、フィルタも呼ぶ。** */
  Process *pr;
  if (use_conpty)
    {
      ConPtyProcess *cp = new ConPtyProcess (bp, process, Process::make_process_marker (bp));
      try
        {
          cp->create (command, execdir, env.wstr ());
        }
      catch (nonlocal_jump &)
        {
          delete cp;
          throw;
        }
      pr = cp;
    }
  else
    {
      NormalProcess *np = new NormalProcess (bp, process, Process::make_process_marker (bp));
      try
        {
          np->create (command, execdir, env.wstr (), show);
        }
      catch (nonlocal_jump &)
        {
          delete np;
          throw;
        }
      pr = np;
    }

  xsymbol_value (Vprocess_list) = pl;
  xprocess_data (process) = pr;
  xprocess_status (process) = PS_RUN;

  bp->lprocess = process;
  bp->modify_mode_line ();

  return process;
}

class SocketProcess: public Process
{
protected:
  sockinet p_so;
  dyn_handle p_read_thread;
  int p_error_code;

  virtual u_int read_process ();

public:
  SocketProcess (Buffer *bp, lisp pl, lisp marker) : Process (bp, pl, marker) {}
  virtual ~SocketProcess () {}
  virtual void wait_terminate ();
  virtual void signal_proc ()
    {
      try {p_so.close ();}
      catch (sock_error &e) {FEsocket_error (e.error_code (), e.ope (), e.category ());}
    }
  virtual void kill_proc ()
    {
      try {p_so.close (1);}
      catch (sock_error &e) {FEsocket_error (e.error_code (), e.ope (), e.category ());}
    }
  virtual void send (const char *s, int l) const
    {
      try {p_so.send (s, l);}
      catch (sock_error &e) {FEsocket_error (e.error_code (), e.ope (), e.category ());}
    }
  void create (lisp, lisp);
  virtual int readin (u_char *, int);
};

void
SocketProcess::wait_terminate ()
{
  WaitForSingleObject (p_read_thread, INFINITE);
  terminated (p_error_code);
}

int
SocketProcess::readin (u_char *buf, int size)
{
  try
    {
      return p_so.recv (buf, size);
    }
  catch (sock_error &e)
    {
      p_error_code = e.error_code ();
      return 0;
    }
}

u_int
SocketProcess::read_process ()
{
  if (!p_read_thread.valid ())
    return 0;
  p_error_code = 0;
  read_process_output ();
  notify_term ();
  return 0;
}

void
SocketProcess::create (lisp host, lisp service)
{
  u_int thread_id;
  HANDLE hread_thread = HANDLE (_beginthreadex (0, 0, Process::read_process, this,
                                                CREATE_SUSPENDED, &thread_id));
  if (!hread_thread)
    FEsimple_error (Ecreate_thread_failed);

  try
    {
      Fbegin_wait_cursor ();
      sockinet::saddr addr (host, service);
      p_so.set_eof_error_p (0);
      p_so.create ();
      p_so.connect (addr);
    }
  catch (sock_error &e)
    {
      Fend_wait_cursor ();
      ResumeThread (hread_thread);
      WaitForSingleObject (hread_thread, INFINITE);
      FEsocket_error (e.error_code (), e.ope (), e.category ());
    }

  Fend_wait_cursor ();
  p_read_thread.fix (hread_thread);
  ResumeThread (hread_thread);
}

lisp
Fopen_network_stream (lisp buffer, lisp host, lisp service, lisp keys)
{
  Buffer *bp = Buffer::coerce_to_buffer (buffer);
  if (buffer_has_process (bp))
    FEsimple_error (Esubprocess_is_already_running);

  lisp incode, outcode;
  process_io_encoding (incode, outcode, keys);
  lisp x = find_keyword (Keol_code, keys, 0);
  if (!x)
    x = find_keyword (Knewline_code, keys);
  eol_code eol = process_eol_code (x);

  lisp process = make_process ();
  lisp pl = xcons (process, xsymbol_value (Vprocess_list));

  xprocess_buffer (process) = bp->lbp;
  xprocess_command (process) = xcons (host, service);
  xprocess_incode (process) = incode;
  xprocess_outcode (process) = outcode;
  xprocess_eol_code (process) = eol;

  SocketProcess *pr = new SocketProcess (bp, process, Process::make_process_marker (bp));
  try
    {
      protect_gc gcpro1 (pl);
      protect_gc gcpro2 (pr->marker ());
      pr->create (host, service);
    }
  catch (nonlocal_jump &)
    {
      delete pr;
      throw;
    }

  xsymbol_value (Vprocess_list) = pl;
  xprocess_data (process) = pr;
  xprocess_status (process) = PS_RUN;

  bp->lprocess = process;
  bp->modify_mode_line ();

  return process;
}

// Find the ConPtyProcess for a buffer, or NULL if none.
static ConPtyProcess *
find_conpty_process (const Buffer *bp)
{
  for (lisp p = xsymbol_value (Vprocess_list); consp (p); p = xcdr (p))
    {
      ProcessBase *pr = xprocess_data (xcar (p));
      if (pr && pr->process_buffer () == bp->lbp)
        {
          ConPtyProcess *cp = dynamic_cast<ConPtyProcess *>(pr);
          if (cp && cp->term ())
            return cp;
        }
    }
  return 0;
}

// Return the Terminal screen owned by a buffer, or NULL.  This deliberately
// does not require a live process: the final screen stays reviewable after exit.
Terminal *
buffer_terminal (const Buffer *bp)
{
  return bp->b_terminal;
}

// Send raw data to the buffer's ConPTY process.
int
buffer_terminal_send (const Buffer *bp, const char *data, int len)
{
  ConPtyProcess *cp = find_conpty_process (bp);
  if (cp)
    {
      cp->send (data, len);
      return 1;
    }
  return 0;
}

// Resize the buffer's ConPTY terminal and pseudo console.
void
buffer_terminal_resize (const Buffer *bp, int rows, int cols)
{
  ConPtyProcess *cp = find_conpty_process (bp);
  if (!cp || !cp->term ())
    return;
  terminal_lock ();
  cp->term ()->resize (rows, cols);
  terminal_unlock ();
  if (cp->hpc () && pResizePseudoConsole)
    {
      COORD size;
      size.X = (SHORT)cols;
      size.Y = (SHORT)rows;
      pResizePseudoConsole (cp->hpc (), size);
    }
}

int
buffer_has_process (const Buffer *bp)
{
  for (lisp p = xsymbol_value (Vprocess_list); consp (p); p = xcdr (p))
    if (xprocess_data (xcar (p))
        && xprocess_data (xcar (p))->process_buffer () == bp->lbp)
      return 1;
  return 0;
}

int
query_kill_subprocesses ()
{
  if (!consp (xsymbol_value (Vprocess_list)))
    return 1;
  if (!yes_or_no_p (Msubprocesses_are_running))
    return 0;
  for (lisp p = xsymbol_value (Vprocess_list); consp (p); p = xcdr (p))
    if (xprocess_data (xcar (p)))
      xprocess_data (xcar (p))->signal_proc ();
  return 1;
}

void
process_gc_mark (void (*fn)(lisp))
{
  for (lisp p = xsymbol_value (Vprocess_list); consp (p); p = xcdr (p))
    {
      ProcessBase *pr = xprocess_data (xcar (p));
      if (pr)
        {
          (*fn)(pr->filter ());
          (*fn)(pr->sentinel ());
          (*fn)(pr->marker ());
        }
    }
}














/* in_process_send_string と process_output_byte_stream は
   src/core/process-lisp.cc へ移した (両フロントエンドで 1 文字も違わず、
   基底の virtual だけで書ける)。 */







static void
se_error (lisp lpath, int e)
{
  switch (e)
    {
    case SE_ERR_ASSOCINCOMPLETE:
      FEsimple_error (Eassoc_incomplete, lpath);

    case SE_ERR_DDEBUSY:
      FEdde_busy ();

    case SE_ERR_DDEFAIL:
      FEdde_error (lpath);

    case SE_ERR_DDETIMEOUT:
      FEdde_busy ();

    case SE_ERR_NOASSOC:
      FEsimple_error (Eno_assoc, lpath);

    case SE_ERR_SHARE:
      file_error (ERROR_SHARING_VIOLATION, lpath);

    case 0:
    case SE_ERR_OOM:
      FEstorage_error ();

    case SE_ERR_ACCESSDENIED:
      file_error (ERROR_ACCESS_DENIED, lpath);

    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
    case ERROR_BAD_FORMAT:
      file_error (e, lpath);

    default:
      FEsimple_win32_error (e);
    }
}

lisp
Fshell_execute (lisp lpath, lisp ldir, lisp lparam, lisp keys)
{
  /* Phase 2-5: route paths / params / verb to ShellExecuteW as UTF-16
     end-to-end, no cp932 detour.                                            */
  wchar_t wpath_buf[PATH_MAX + 1];
  wchar_t wdir_buf[PATH_MAX + 1];
  wchar_t *wpath = 0, *wdir = 0, *wparam = 0, *wverb = 0;

  if (ldir == Qt)
    {
      check_string (lpath);
      wpath = (wchar_t *)alloca (i2wl (lpath) * sizeof (wchar_t));
      i2w (lpath, (ucs2_t *)wpath);
    }
  else
    {
      pathname2wstr (lpath, wpath_buf);
      map_sl_to_backsl (wpath_buf, (int)wcslen (wpath_buf));
      wpath = wpath_buf;

      if (ldir && ldir != Qnil)
        pathname2wstr (ldir, wdir_buf);
      else
        pathname2wstr (Fdirectory_namestring (lpath), wdir_buf);
      map_sl_to_backsl (wdir_buf, (int)wcslen (wdir_buf));
      wdir = wdir_buf;
    }

  if (lparam && lparam != Qnil)
    {
      check_string (lparam);
      wparam = (wchar_t *)alloca (i2wl (lparam) * sizeof (wchar_t));
      i2w (lparam, (ucs2_t *)wparam);
    }

  UINT omode = SetErrorMode (0);
  if (wdir)
    ::SetCurrentDirectoryW (wdir);

  if (xsymbol_value (Vshell_execute_disregards_shift_key) != Qnil)
    {
      BYTE b[256];
      GetKeyboardState (b);
      b[VK_SHIFT] = 0;
      SetKeyboardState (b);
    }

  DWORD e;
  typedef int (WINAPI *SHELLEXECUTEEXW_FN)(SHELLEXECUTEINFOW *);
  SHELLEXECUTEEXW_FN ex = (xsymbol_value (Vuse_shell_execute_ex) != Qnil
                       ? (SHELLEXECUTEEXW_FN)GetProcAddress (GetModuleHandleW (L"shell32.dll"),
                                                              "ShellExecuteExW")
                       : 0);

  lisp lverb = find_keyword (Kverb, keys);
  if (lverb != Qnil)
    {
      lverb = Fstring (lverb);
      wverb = (wchar_t *)alloca (i2wl (lverb) * sizeof (wchar_t));
      i2w (lverb, (ucs2_t *)wverb);
    }

  if (ex)
    {
      SHELLEXECUTEINFOW sei = {sizeof sei};
      sei.fMask = SEE_MASK_FLAG_NO_UI;
      sei.hwnd = get_active_window ();
      sei.lpFile = wpath;
      sei.lpParameters = wparam;
      sei.lpDirectory = wdir;
      sei.lpVerb = wverb;
      sei.nShow = SW_SHOW;
      e = (*ex)(&sei) ? 33 : DWORD (sei.hInstApp);
    }
  else
    e = DWORD (ShellExecuteW (get_active_window (), wverb ? wverb : L"open",
                              wpath, wparam, wdir, SW_SHOWNORMAL));
  if (wdir)
    WINFS::SetCurrentDirectory (sysdep.curdir);
  SetErrorMode (omode);
  if (e <= 32)
    se_error (lpath, e);
  return Qt;
}
