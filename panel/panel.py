#!/usr/bin/env python3
"""Локальная веб-панель для Xrayebator. Слушает только 127.0.0.1."""
from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import secrets
import subprocess
import time
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Optional
from urllib.parse import urlparse

BIND = os.environ.get("PANEL_BIND", "127.0.0.1")
PORT = int(os.environ.get("PANEL_PORT_INTERNAL", "18080"))
USER = os.environ.get("PANEL_USER", "admin")
PASSWORD_HASH = os.environ.get("PANEL_PASSWORD_SHA256", "")
SESSION_SECRET = os.environ.get("PANEL_SESSION_SECRET") or secrets.token_hex(32)
XRAYEBATOR = os.environ.get("XRAYEBATOR_BIN", "/usr/local/bin/xrayebator")
NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,32}$")
TRANSPORTS = ("tcp", "tcp-utls", "tcp-xudp", "tcp-mux", "grpc", "xhttp")

SESSIONS: dict[str, float] = {}
LOGIN_HITS: dict[str, list[float]] = {}
SESSION_TTL = 12 * 3600


def _sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _run(args: list[str], timeout: int = 120) -> tuple[int, str, str]:
    proc = subprocess.run(
        args,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return proc.returncode, proc.stdout or "", proc.stderr or ""


def _cli(*args: str, timeout: int = 180) -> dict:
    code, out, err = _run([XRAYEBATOR, *args], timeout=timeout)
    text = (out or err or "").strip()
    try:
        data = json.loads(text) if text else {}
    except json.JSONDecodeError:
        data = {"raw": text}
    if not isinstance(data, dict):
        data = {"data": data}
    data.setdefault("ok", code == 0)
    if code != 0:
        data.setdefault("error", err.strip() or text or f"exit {code}")
    return data


def _profiles() -> object:
    code, out, err = _run([XRAYEBATOR, "profiles"], timeout=60)
    text = (out or "").strip()
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        return {"ok": False, "error": err or text or "profiles parse error"}


HTML = r"""<!DOCTYPE html>
<html lang="ru">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Xray Server Panel</title>
  <style>
    :root { --bg:#0e1412; --card:#17211e; --ink:#e8f0ec; --muted:#8aa097; --line:#2a3a34; --acc:#3dcc8c; --bad:#e06c75; --warn:#e5c07b; }
    * { box-sizing:border-box; }
    body { margin:0; background:radial-gradient(circle at 10% 0%, #1a2a24, var(--bg) 45%); color:var(--ink); font:15px/1.5 ui-sans-serif,system-ui,Segoe UI,sans-serif; }
    header { display:flex; justify-content:space-between; align-items:center; padding:18px 28px; border-bottom:1px solid var(--line); }
    header strong { color:var(--acc); letter-spacing:.04em; }
    main { max-width:1100px; margin:0 auto; padding:28px 20px 80px; }
    .grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(220px,1fr)); gap:14px; }
    .card { background:var(--card); border:1px solid var(--line); border-radius:16px; padding:18px; }
    h1,h2 { font-weight:600; margin:0 0 12px; }
    .muted { color:var(--muted); }
    .ok { color:var(--acc); } .bad { color:var(--bad); }
    button, .btn { background:var(--acc); color:#052016; border:0; border-radius:10px; padding:10px 14px; font-weight:700; cursor:pointer; }
    button.ghost { background:transparent; color:var(--ink); border:1px solid var(--line); }
    input, select { width:100%; background:#0c1210; color:var(--ink); border:1px solid var(--line); border-radius:10px; padding:10px 12px; }
    table { width:100%; border-collapse:collapse; }
    th, td { text-align:left; padding:10px 8px; border-bottom:1px solid var(--line); font-size:13px; vertical-align:top; }
    a { color:var(--acc); }
    .row { display:flex; gap:10px; flex-wrap:wrap; }
    .login { max-width:380px; margin:12vh auto; }
    pre { white-space:pre-wrap; word-break:break-all; background:#0c1210; padding:12px; border-radius:10px; }
    .toast { position:fixed; bottom:18px; right:18px; background:#102019; border:1px solid var(--acc); padding:12px 16px; border-radius:12px; display:none; }
  </style>
</head>
<body>
  <div id="app"></div>
  <div class="toast" id="toast"></div>
  <script>
    const $ = (sel) => document.querySelector(sel);
    const app = document.getElementById('app');
    const toast = (m) => { const t=$('#toast'); t.textContent=m; t.style.display='block'; setTimeout(()=>t.style.display='none', 2800); };
    async function api(path, opts={}) {
      const r = await fetch(path, {credentials:'same-origin', headers:{'Content-Type':'application/json', ...(opts.headers||{})}, ...opts});
      const data = await r.json().catch(()=>({}));
      if (r.status === 401) { renderLogin(); throw new Error('auth'); }
      if (!r.ok || data.ok === false) throw new Error(data.error || r.statusText);
      return data;
    }
    function renderLogin() {
      app.innerHTML = `<main class="login card"><h1>Вход в панель</h1>
        <p class="muted">Учётные данные из /root/xray-setup-info.txt</p>
        <form id="lf"><label>Логин</label><input name="user" autocomplete="username">
        <label style="margin-top:10px;display:block">Пароль</label><input name="password" type="password" autocomplete="current-password">
        <button style="margin-top:16px;width:100%">Войти</button></form></main>`;
      $('#lf').onsubmit = async (e) => {
        e.preventDefault();
        const fd = new FormData(e.target);
        try {
          await api('/api/login', {method:'POST', body: JSON.stringify({user:fd.get('user'), password:fd.get('password')})});
          await renderApp();
        } catch (err) { toast(err.message || 'Ошибка входа'); }
      };
    }
    function pill(ok, yes, no) { return `<span class="${ok?'ok':'bad'}">${ok?yes:no}</span>`; }
    async function renderApp() {
      const [me, inspect, profiles] = await Promise.all([
        api('/api/me'), api('/api/inspect'), api('/api/profiles')
      ]);
      const list = Array.isArray(profiles.data) ? profiles.data : (Array.isArray(profiles) ? profiles : []);
      const i = inspect;
      app.innerHTML = `
        <header><strong>XRAY SERVER PANEL</strong><div class="row">
          <span class="muted">${me.user}</span>
          <button class="ghost" id="logout">Выход</button></div></header>
        <main>
          <h1>Состояние</h1>
          <div class="grid">
            <div class="card"><div class="muted">Xray</div><h2>${pill(i.xray==='running','работает', i.xray||'нет')}</h2></div>
            <div class="card"><div class="muted">Менеджер</div><h2>${i.manager||'—'}</h2></div>
            <div class="card"><div class="muted">Подписка</div><h2>${i.subscription_mode||'—'} · ${i.subscription_service||''}</h2></div>
            <div class="card"><div class="muted">Профили / маршруты</div><h2>${i.profile_count||0} / ${i.route_count||0}</h2></div>
          </div>
          <div class="card" style="margin-top:18px">
            <h2>Маскировка Reality</h2>
            <p class="muted">SNI и dest берутся из установки. Self-steal слушает 127.0.0.1:9444.</p>
            <p>Домен: <code>${i.selfsteal_domain||'не задан (чужой SNI)'}</code></p>
          </div>
          <div class="card" style="margin-top:18px">
            <h2>Профили</h2>
            <table><thead><tr><th>Имя</th><th>Транспорт</th><th>Порт / SNI</th><th>Подписка</th><th></th></tr></thead>
            <tbody>${list.map(p => `<tr>
              <td><b>${p.name||''}</b><div class="muted">${p.uuid||''}</div></td>
              <td>${p.transport||''}${p.multi_route?' · multi':''}<div class="muted">${p.routes||0} routes</div></td>
              <td>${p.port||''}<div class="muted">${p.sni||''}</div></td>
              <td>${p.subscription_url?`<a href="${p.subscription_url}" target="_blank">HAPP</a><div class="muted"><a href="${p.subscription_url_clash||''}">Clash</a> · <a href="${p.subscription_url_singbox||''}">sing-box</a></div>`:'—'}</td>
              <td><button class="ghost" data-copy="${p.subscription_url||''}">URL</button>
                  <button class="ghost" data-revoke="${p.name}">Revoke</button>
                  <button class="ghost" data-del="${p.name}">Удалить</button></td>
            </tr>`).join('') || '<tr><td colspan="5" class="muted">Профилей нет</td></tr>'}</tbody></table>
          </div>
          <div class="card" style="margin-top:18px">
            <h2>Новый профиль</h2>
            <form id="cf" class="row">
              <input name="name" placeholder="имя" required style="max-width:220px">
              <select name="transport">${['tcp','tcp-utls','tcp-xudp','grpc','xhttp'].map(t=>`<option>${t}</option>`).join('')}</select>
              <button>Создать</button>
            </form>
            <p class="muted">Мультимаршрутный HAPP-профиль создаётся quickstart при установке.</p>
          </div>
        </main>`;
      $('#logout').onclick = async () => { await api('/api/logout', {method:'POST', body:'{}'}); renderLogin(); };
      $('#cf').onsubmit = async (e) => {
        e.preventDefault();
        const fd = new FormData(e.target);
        try {
          await api('/api/profile-create', {method:'POST', body: JSON.stringify({name:fd.get('name'), transport:fd.get('transport')})});
          toast('Профиль создан'); await renderApp();
        } catch (err) { toast(err.message); }
      };
      app.querySelectorAll('[data-copy]').forEach(b => b.onclick = () => {
        if (!b.dataset.copy) return; navigator.clipboard.writeText(b.dataset.copy); toast('Ссылка скопирована');
      });
      app.querySelectorAll('[data-revoke]').forEach(b => b.onclick = async () => {
        if (!confirm('Сменить токен подписки? Старая ссылка перестанет работать.')) return;
        try { await api('/api/profile-revoke', {method:'POST', body: JSON.stringify({name:b.dataset.revoke})}); toast('Токен обновлён'); await renderApp(); }
        catch (err) { toast(err.message); }
      });
      app.querySelectorAll('[data-del]').forEach(b => b.onclick = async () => {
        if (!confirm('Удалить профиль '+b.dataset.del+'?')) return;
        try { await api('/api/profile-delete', {method:'POST', body: JSON.stringify({name:b.dataset.del})}); toast('Удалено'); await renderApp(); }
        catch (err) { toast(err.message); }
      });
    }
    api('/api/me').then(renderApp).catch(renderLogin);
  </script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    server_version = "XrayPanel/1.0"

    def log_message(self, fmt: str, *args) -> None:
        return

    def _json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _html(self) -> None:
        body = HTML.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _cookie(self) -> SimpleCookie:
        raw = self.headers.get("Cookie", "")
        c = SimpleCookie()
        if raw:
            c.load(raw)
        return c

    def _sid(self) -> Optional[str]:
        c = self._cookie()
        if "sid" not in c:
            return None
        sid = c["sid"].value
        exp = SESSIONS.get(sid)
        if not exp or exp < time.time():
            SESSIONS.pop(sid, None)
            return None
        return sid

    def _need_auth(self) -> bool:
        if self._sid():
            return False
        self._json(401, {"ok": False, "error": "unauthorized"})
        return True

    def _read_json(self) -> dict:
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            data = json.loads(raw.decode("utf-8") or "{}")
        except json.JSONDecodeError:
            return {}
        return data if isinstance(data, dict) else {}

    def _set_session(self) -> str:
        sid = secrets.token_urlsafe(32)
        SESSIONS[sid] = time.time() + SESSION_TTL
        return sid

    def _rate_ok(self) -> bool:
        ip = self.client_address[0]
        now = time.time()
        hits = [t for t in LOGIN_HITS.get(ip, []) if now - t < 60]
        hits.append(now)
        LOGIN_HITS[ip] = hits
        return len(hits) <= 8

    def do_GET(self) -> None:
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            self._html()
            return
        if path == "/api/me":
            if self._need_auth():
                return
            self._json(200, {"ok": True, "user": USER})
            return
        if path == "/api/inspect":
            if self._need_auth():
                return
            data = _cli("inspect", "--json")
            domain = ""
            try:
                with open("/usr/local/etc/xray/.selfsteal_domain", encoding="utf-8") as f:
                    domain = f.read().strip()
            except OSError:
                pass
            data["selfsteal_domain"] = domain
            self._json(200, data)
            return
        if path == "/api/profiles":
            if self._need_auth():
                return
            payload = _profiles()
            self._json(200, {"ok": True, "data": payload})
            return
        self._json(404, {"ok": False, "error": "not found"})

    def do_POST(self) -> None:
        path = urlparse(self.path).path
        body = self._read_json()
        if path == "/api/login":
            if not self._rate_ok():
                self._json(429, {"ok": False, "error": "too many attempts"})
                return
            user = str(body.get("user") or "")
            password = str(body.get("password") or "")
            good_user = hmac.compare_digest(user, USER)
            good_pass = PASSWORD_HASH and hmac.compare_digest(_sha256(password), PASSWORD_HASH)
            if not (good_user and good_pass):
                time.sleep(0.4)
                self._json(401, {"ok": False, "error": "неверный логин или пароль"})
                return
            sid = self._set_session()
            cookie = f"sid={sid}; HttpOnly; SameSite=Strict; Path=/; Max-Age={SESSION_TTL}"
            payload = json.dumps({"ok": True}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Set-Cookie", cookie)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if path == "/api/logout":
            sid = self._sid()
            if sid:
                SESSIONS.pop(sid, None)
            self._json(200, {"ok": True})
            return
        if self._need_auth():
            return
        name = str(body.get("name") or "")
        if path == "/api/profile-create":
            if not NAME_RE.match(name):
                self._json(400, {"ok": False, "error": "некорректное имя"})
                return
            transport = str(body.get("transport") or "tcp")
            if transport not in TRANSPORTS:
                self._json(400, {"ok": False, "error": "некорректный транспорт"})
                return
            self._json(200, _cli("profile-create", "--name", name, "--transport", transport, timeout=240))
            return
        if path == "/api/profile-revoke":
            if not NAME_RE.match(name):
                self._json(400, {"ok": False, "error": "некорректное имя"})
                return
            self._json(200, _cli("profile-revoke", "--name", name))
            return
        if path == "/api/profile-delete":
            if not NAME_RE.match(name):
                self._json(400, {"ok": False, "error": "некорректное имя"})
                return
            self._json(200, _cli("profile-delete", "--name", name))
            return
        self._json(404, {"ok": False, "error": "not found"})


def main() -> None:
    if not PASSWORD_HASH:
        raise SystemExit("PANEL_PASSWORD_SHA256 is required")
    httpd = ThreadingHTTPServer((BIND, PORT), Handler)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
