from __future__ import annotations

import queue
import re
import threading
import tkinter as tk
from collections.abc import Callable
from pathlib import Path
from tkinter import messagebox, ttk

from remote_chat import (
    DEFAULT_KEY,
    DEFAULT_METADATA_NAME,
    DEFAULT_MODEL_NAME,
    DEFAULT_REMOTE_ROOT,
    DEFAULT_TOKENIZER,
    RemoteFPGA,
    RemoteFPGAChat,
)


BG = "#eef1f5"
PANEL = "#ffffff"
SIDEBAR = "#111827"
SIDEBAR_FIELD = "#1f2937"
SIDEBAR_TEXT = "#f9fafb"
MUTED = "#6b7280"
SIDEBAR_MUTED = "#9ca3af"
TEXT = "#18202b"
BLUE = "#2563eb"
BLUE_HOVER = "#1d4ed8"
GREEN = "#16a34a"
AMBER = "#d97706"
RED = "#dc2626"
BORDER = "#d8dee8"


class RemoteQwenApp:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("FPGA Qwen Remote")
        self.root.geometry("1120x760")
        self.root.minsize(860, 620)
        self.root.configure(bg=BG)

        self.messages: list[dict[str, str]] = []
        self.remote: RemoteFPGA | None = None
        self.chat: RemoteFPGAChat | None = None
        self.busy = False
        self.events: queue.Queue[tuple[str, object]] = queue.Queue()
        self.log_window: tk.Toplevel | None = None

        self.host_var = tk.StringVar(value="192.168.1.143")
        self.user_var = tk.StringVar(value="viva")
        self.status_var = tk.StringVar(value="正在检查")
        self.activity_var = tk.StringVar(value="准备就绪")

        self._configure_style()
        self._build_ui()
        self.root.protocol("WM_DELETE_WINDOW", self._on_close)
        self.root.after(100, self._drain_events)
        self.root.after(300, self.check_status)

    def _configure_style(self) -> None:
        style = ttk.Style(self.root)
        style.theme_use("clam")
        style.configure(
            "App.Horizontal.TProgressbar",
            troughcolor="#dbe2ea",
            background=BLUE,
            bordercolor="#dbe2ea",
            lightcolor=BLUE,
            darkcolor=BLUE,
            thickness=4,
        )

    def _build_ui(self) -> None:
        shell = tk.Frame(self.root, bg=BG)
        shell.pack(fill="both", expand=True)

        self.sidebar = tk.Frame(shell, bg=SIDEBAR, width=252)
        self.sidebar.pack(side="left", fill="y")
        self.sidebar.pack_propagate(False)

        main = tk.Frame(shell, bg=BG)
        main.pack(side="left", fill="both", expand=True)

        self._build_sidebar()
        self._build_main(main)
        self._build_log_window()

    def _build_sidebar(self) -> None:
        brand = tk.Frame(self.sidebar, bg=SIDEBAR)
        brand.pack(fill="x", padx=24, pady=(28, 30))
        tk.Label(
            brand,
            text="FPGA QWEN",
            bg=SIDEBAR,
            fg=SIDEBAR_TEXT,
            font=("Microsoft YaHei UI", 15, "bold"),
            anchor="w",
        ).pack(fill="x")
        tk.Label(
            brand,
            text="REMOTE CONSOLE",
            bg=SIDEBAR,
            fg="#60a5fa",
            font=("Segoe UI", 8, "bold"),
            anchor="w",
        ).pack(fill="x", pady=(3, 0))

        status_block = tk.Frame(self.sidebar, bg=SIDEBAR)
        status_block.pack(fill="x", padx=24, pady=(0, 28))
        self._side_caption(status_block, "硬件状态")
        status_row = tk.Frame(status_block, bg=SIDEBAR)
        status_row.pack(fill="x", pady=(9, 0))
        self.status_dot = tk.Canvas(
            status_row, width=12, height=12, bg=SIDEBAR, highlightthickness=0
        )
        self.status_dot.pack(side="left")
        self.status_dot_id = self.status_dot.create_oval(
            2, 2, 10, 10, fill=AMBER, outline=""
        )
        self.status_label = tk.Label(
            status_row,
            textvariable=self.status_var,
            bg=SIDEBAR,
            fg=SIDEBAR_TEXT,
            font=("Microsoft YaHei UI", 9, "bold"),
            anchor="w",
        )
        self.status_label.pack(side="left", padx=(8, 0))

        connection = tk.Frame(self.sidebar, bg=SIDEBAR)
        connection.pack(fill="x", padx=24)
        self._side_caption(connection, "连接")
        tk.Label(
            connection,
            text="主机",
            bg=SIDEBAR,
            fg=SIDEBAR_MUTED,
            font=("Microsoft YaHei UI", 8),
            anchor="w",
        ).pack(fill="x", pady=(12, 5))
        self.host_entry = self._dark_entry(connection, self.host_var)
        tk.Label(
            connection,
            text="用户",
            bg=SIDEBAR,
            fg=SIDEBAR_MUTED,
            font=("Microsoft YaHei UI", 8),
            anchor="w",
        ).pack(fill="x", pady=(12, 5))
        self.user_entry = self._dark_entry(connection, self.user_var)

        actions = tk.Frame(self.sidebar, bg=SIDEBAR)
        actions.pack(fill="x", padx=24, pady=(22, 0))
        self.status_button = self._button(
            actions, "检查状态", self.check_status, SIDEBAR_FIELD, "#374151"
        )
        self.status_button.pack(fill="x", pady=(0, 9))
        self.load_button = self._button(
            actions, "加载模型", self.load_model, BLUE, BLUE_HOVER
        )
        self.load_button.pack(fill="x", pady=(0, 9))
        self.log_button = self._button(
            actions, "运行日志", self._show_log, SIDEBAR_FIELD, "#374151"
        )
        self.log_button.pack(fill="x")

        footer = tk.Frame(self.sidebar, bg=SIDEBAR)
        footer.pack(side="bottom", fill="x", padx=24, pady=24)
        tk.Frame(footer, height=1, bg="#283141").pack(fill="x", pady=(0, 14))
        tk.Label(
            footer,
            text="XDMA  ·  C0 DDR  ·  Q10",
            bg=SIDEBAR,
            fg=SIDEBAR_MUTED,
            font=("Segoe UI", 8),
            anchor="w",
        ).pack(fill="x")

    def _build_main(self, main: tk.Frame) -> None:
        header = tk.Frame(main, bg=BG)
        header.pack(fill="x", padx=32, pady=(26, 18))
        title_group = tk.Frame(header, bg=BG)
        title_group.pack(side="left")
        tk.Label(
            title_group,
            text="对话",
            bg=BG,
            fg=TEXT,
            font=("Microsoft YaHei UI", 18, "bold"),
            anchor="w",
        ).pack(anchor="w")
        tk.Label(
            title_group,
            text="模型自主结束生成",
            bg=BG,
            fg=MUTED,
            font=("Microsoft YaHei UI", 9),
            anchor="w",
        ).pack(anchor="w", pady=(3, 0))
        self.clear_button = self._button(
            header, "清空对话", self.clear_chat, "#dde3eb", "#cfd7e2", fg=TEXT
        )
        self.clear_button.pack(side="right")

        conversation_border = tk.Frame(main, bg=BORDER)
        conversation_border.pack(fill="both", expand=True, padx=32)
        conversation = tk.Frame(conversation_border, bg=PANEL)
        conversation.pack(fill="both", expand=True, padx=1, pady=1)

        self.transcript = tk.Text(
            conversation,
            wrap="word",
            state="disabled",
            relief="flat",
            borderwidth=0,
            padx=26,
            pady=22,
            font=("Microsoft YaHei UI", 10),
            bg=PANEL,
            fg=TEXT,
            selectbackground="#bfdbfe",
        )
        self.transcript.pack(side="left", fill="both", expand=True)
        transcript_scroll = ttk.Scrollbar(
            conversation, orient="vertical", command=self.transcript.yview
        )
        transcript_scroll.pack(side="right", fill="y")
        self.transcript.configure(yscrollcommand=transcript_scroll.set)
        self.transcript.tag_configure(
            "user_name", foreground=BLUE, font=("Microsoft YaHei UI", 9, "bold")
        )
        self.transcript.tag_configure(
            "assistant_name", foreground=GREEN, font=("Microsoft YaHei UI", 9, "bold")
        )
        self.transcript.tag_configure(
            "system", foreground=MUTED, font=("Microsoft YaHei UI", 9, "bold")
        )
        self.transcript.tag_configure("body", spacing1=5, spacing3=18, lmargin2=0)

        activity = tk.Frame(main, bg=BG)
        activity.pack(fill="x", padx=32, pady=(12, 8))
        self.activity_label = tk.Label(
            activity,
            textvariable=self.activity_var,
            bg=BG,
            fg=MUTED,
            font=("Microsoft YaHei UI", 9),
            anchor="w",
        )
        self.activity_label.pack(fill="x")
        self.progress = ttk.Progressbar(
            activity, mode="indeterminate", style="App.Horizontal.TProgressbar"
        )
        self.progress.pack(fill="x", pady=(7, 0))

        composer_border = tk.Frame(main, bg=BORDER)
        composer_border.pack(fill="x", padx=32, pady=(0, 28))
        composer = tk.Frame(composer_border, bg=PANEL)
        composer.pack(fill="x", padx=1, pady=1)
        composer.grid_columnconfigure(0, weight=1)
        self.prompt = tk.Text(
            composer,
            height=4,
            wrap="word",
            font=("Microsoft YaHei UI", 10),
            relief="flat",
            borderwidth=0,
            padx=16,
            pady=13,
            bg=PANEL,
            fg=TEXT,
            insertbackground=TEXT,
            selectbackground="#bfdbfe",
        )
        self.prompt.grid(row=0, column=0, sticky="nsew")
        self.prompt.bind("<Control-Return>", self._send_from_key)
        self.send_button = self._button(
            composer, "发送", self.send_message, BLUE, BLUE_HOVER
        )
        self.send_button.grid(row=0, column=1, padx=12, pady=12, sticky="ns")

    def _build_log_window(self) -> None:
        self.log_window = tk.Toplevel(self.root)
        self.log_window.title("FPGA 运行日志")
        self.log_window.geometry("900x520")
        self.log_window.configure(bg="#0b1017")
        self.log_window.withdraw()
        self.log_window.protocol("WM_DELETE_WINDOW", self.log_window.withdraw)
        self.log = tk.Text(
            self.log_window,
            wrap="none",
            state="disabled",
            font=("Cascadia Mono", 9),
            bg="#0b1017",
            fg="#d7dde4",
            insertbackground="#ffffff",
            padx=14,
            pady=14,
            relief="flat",
        )
        self.log.pack(side="left", fill="both", expand=True)
        scrollbar = ttk.Scrollbar(
            self.log_window, orient="vertical", command=self.log.yview
        )
        scrollbar.pack(side="right", fill="y")
        self.log.configure(yscrollcommand=scrollbar.set)

    @staticmethod
    def _side_caption(parent: tk.Widget, text: str) -> None:
        tk.Label(
            parent,
            text=text.upper(),
            bg=SIDEBAR,
            fg=SIDEBAR_MUTED,
            font=("Microsoft YaHei UI", 8, "bold"),
            anchor="w",
        ).pack(fill="x")

    @staticmethod
    def _dark_entry(parent: tk.Widget, variable: tk.StringVar) -> tk.Entry:
        entry = tk.Entry(
            parent,
            textvariable=variable,
            bg=SIDEBAR_FIELD,
            fg=SIDEBAR_TEXT,
            insertbackground=SIDEBAR_TEXT,
            disabledbackground="#18202d",
            disabledforeground="#7d8796",
            relief="flat",
            borderwidth=0,
            font=("Segoe UI", 10),
        )
        entry.pack(fill="x", ipady=8)
        return entry

    @staticmethod
    def _button(
        parent: tk.Widget,
        text: str,
        command: Callable[[], None],
        bg: str,
        active_bg: str,
        fg: str = "#ffffff",
    ) -> tk.Button:
        return tk.Button(
            parent,
            text=text,
            command=command,
            bg=bg,
            activebackground=active_bg,
            fg=fg,
            activeforeground=fg,
            disabledforeground="#8992a0",
            relief="flat",
            borderwidth=0,
            cursor="hand2",
            font=("Microsoft YaHei UI", 9, "bold"),
            padx=16,
            pady=9,
        )

    def _make_remote(self) -> RemoteFPGA:
        host = self.host_var.get().strip()
        user = self.user_var.get().strip()
        if not host or not user:
            raise ValueError("主机和用户不能为空。")
        return RemoteFPGA(
            host,
            user,
            DEFAULT_KEY,
            DEFAULT_REMOTE_ROOT,
            1_800_000,
            DEFAULT_METADATA_NAME,
            DEFAULT_MODEL_NAME,
        )

    def _set_busy(self, busy: bool, label: str | None = None) -> None:
        self.busy = busy
        state = "disabled" if busy else "normal"
        for widget in (
            self.host_entry,
            self.user_entry,
            self.status_button,
            self.load_button,
            self.send_button,
        ):
            widget.configure(state=state)
        if busy:
            self.progress.start(10)
            if label:
                self.activity_var.set(label)
                self.activity_label.configure(fg=AMBER)
        else:
            self.progress.stop()

    def _set_status(self, text: str, color: str) -> None:
        self.status_var.set(text)
        self.status_dot.itemconfigure(self.status_dot_id, fill=color)

    def _start(
        self,
        label: str,
        worker: Callable[[], tuple[Callable[[object], None], object]],
        error_callback: Callable[[], None] | None = None,
    ) -> None:
        if self.busy:
            return
        self._set_busy(True, label)

        def run() -> None:
            try:
                self.events.put(("success", worker()))
            except Exception as error:
                self.events.put(("error", (error, error_callback)))

        threading.Thread(target=run, daemon=True).start()

    def _drain_events(self) -> None:
        try:
            while True:
                kind, payload = self.events.get_nowait()
                if kind == "progress":
                    self._handle_progress(str(payload))
                    continue
                self._set_busy(False)
                if kind == "success":
                    callback, result = payload
                    callback(result)
                else:
                    error, error_callback = payload
                    if error_callback is not None:
                        error_callback()
                    self._set_status("操作失败", RED)
                    self.activity_var.set("操作失败")
                    self.activity_label.configure(fg=RED)
                    self._append_log(f"ERROR: {error}")
                    messagebox.showerror("FPGA Qwen Remote", str(error))
        except queue.Empty:
            pass
        self.root.after(100, self._drain_events)

    def check_status(self) -> None:
        def worker() -> tuple[Callable[[object], None], object]:
            remote = self._make_remote()
            output = remote.info()
            self.remote = remote
            self.chat = None
            return self._status_complete, output

        self._start("正在连接远程 FPGA", worker)

    def _status_complete(self, output: object) -> None:
        text = str(output)
        self._append_log(text)
        healthy = "c0_calib=1" in text and "c0_aresetn=1" in text
        if healthy:
            self._set_status("FPGA 在线", GREEN)
            self.activity_var.set("准备就绪")
            self.activity_label.configure(fg=MUTED)
        else:
            self._set_status("硬件状态异常", RED)
            self.activity_var.set("请检查 MIG 状态")
            self.activity_label.configure(fg=RED)

    def load_model(self) -> None:
        def worker() -> tuple[Callable[[object], None], object]:
            remote = self._make_remote()
            output = remote.load()
            self.remote = remote
            self.chat = None
            return self._load_complete, output

        self._start("正在加载模型到 DDR", worker)

    def _load_complete(self, output: object) -> None:
        self._append_log(str(output))
        self._set_status("模型已加载", GREEN)
        self.activity_var.set("模型已加载，可以开始对话")
        self.activity_label.configure(fg=GREEN)
        self._append_transcript("system", "系统", "模型已加载到 FPGA DDR。")

    def send_message(self) -> None:
        text = self.prompt.get("1.0", "end").strip()
        if not text or self.busy:
            return
        self.prompt.delete("1.0", "end")
        self._append_transcript("user_name", "你", text)
        self.messages.append({"role": "user", "content": text})

        def on_progress(line: str) -> None:
            self.events.put(("progress", line))

        def worker() -> tuple[Callable[[object], None], object]:
            if self.remote is None:
                self.remote = self._make_remote()
            if self.chat is None:
                self.chat = RemoteFPGAChat(self.remote, Path(DEFAULT_TOKENIZER))
            response, runtime_output = self.chat.generate(
                self.messages, None, on_progress
            )
            return self._message_complete, (response, runtime_output)

        def rollback() -> None:
            if self.messages and self.messages[-1].get("role") == "user":
                self.messages.pop()

        self._start("正在准备输入", worker, rollback)

    def _handle_progress(self, line: str) -> None:
        self._append_log(line)
        match = re.search(
            r"QWEN_PROGRESS phase=(\w+) generated=(\d+) elapsed_ms=(\d+)", line
        )
        if not match:
            return
        phase, generated, elapsed_ms = match.groups()
        seconds = int(elapsed_ms) / 1000.0
        if phase == "prefill":
            self.activity_var.set(f"FPGA 正在处理输入  ·  {seconds:.1f} 秒")
        else:
            self.activity_var.set(
                f"FPGA 已生成 {generated} token  ·  {seconds:.1f} 秒"
            )
        self.activity_label.configure(fg=BLUE)

    def _message_complete(self, result: object) -> None:
        response, runtime_output = result
        self.messages.append({"role": "assistant", "content": response})
        self._append_transcript("assistant_name", "FPGA", response)
        if "QWEN_PROGRESS" not in runtime_output:
            self._append_log(runtime_output)
        self._set_status("FPGA 在线", GREEN)
        self.activity_var.set("生成完成")
        self.activity_label.configure(fg=GREEN)
        self.prompt.focus_set()

    def _send_from_key(self, _event: tk.Event) -> str:
        self.send_message()
        return "break"

    def clear_chat(self) -> None:
        if self.busy:
            return
        self.messages.clear()
        self.chat = None
        self.transcript.configure(state="normal")
        self.transcript.delete("1.0", "end")
        self.transcript.configure(state="disabled")
        self.activity_var.set("对话已清空")
        self.activity_label.configure(fg=MUTED)

    def _show_log(self) -> None:
        assert self.log_window is not None
        self.log_window.deiconify()
        self.log_window.lift()

    def _append_transcript(self, name_tag: str, name: str, body: str) -> None:
        self.transcript.configure(state="normal")
        self.transcript.insert("end", f"{name}\n", name_tag)
        self.transcript.insert("end", f"{body}\n", "body")
        self.transcript.configure(state="disabled")
        self.transcript.see("end")

    def _append_log(self, text: str) -> None:
        self.log.configure(state="normal")
        self.log.insert("end", text.rstrip() + "\n")
        self.log.configure(state="disabled")
        self.log.see("end")

    def _on_close(self) -> None:
        if self.busy and not messagebox.askyesno(
            "FPGA Qwen Remote", "操作仍在运行，确定关闭吗？"
        ):
            return
        self.root.destroy()


def main() -> None:
    root = tk.Tk()
    RemoteQwenApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
