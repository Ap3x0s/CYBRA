"""Выдать пользователю каталога права администратора realm cybra в Keycloak.

Зачем скрипт, а не просто настройка в realm-cybra.json: наш администратор
(petrova) приходит из LDAP, а не заведён в Keycloak. Права таких
пользователей Keycloak хранит в своей базе, и в экспорт realm они не
попадают. Значит при пересоздании стенда их надо выдать заново — иначе в
консоль realm cybra войти будет некому, и придётся опять переключаться
из master.

Скрипт идемпотентен: если права уже есть — ничего не делает.

    python scripts/keycloak_grant_realm_admin.py petrova

Почему роль realm-admin, а не что-то узкое: человек, который управляет
каталогом и ролями приложения, должен управлять и realm. Выдавать
отдельные права на каждый раздел (manage-users, manage-clients, ...)
значило бы поддерживать список, который всё равно окажется неполным.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("CYBRA_KEYCLOAK_URL", "http://localhost:8080").rstrip("/")
REALM = os.environ.get("CYBRA_KEYCLOAK_REALM", "cybra")
ADMIN_USER = os.environ.get("CYBRA_KEYCLOAK_ADMIN", "admin")
ADMIN_PASSWORD = os.environ.get("CYBRA_KEYCLOAK_ADMIN_PASSWORD", "admin")


def admin_token() -> str:
    """Токен админа Keycloak. Берётся из realm master — иначе нельзя."""
    data = urllib.parse.urlencode({
        "grant_type": "password",
        "client_id": "admin-cli",
        "username": ADMIN_USER,
        "password": ADMIN_PASSWORD,
    }).encode()
    request = urllib.request.Request(
        f"{BASE}/realms/master/protocol/openid-connect/token",
        data=data,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode())["access_token"]


class Api:
    def __init__(self) -> None:
        self.headers = {
            "Authorization": f"Bearer {admin_token()}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        }

    def get(self, path: str):
        request = urllib.request.Request(
            f"{BASE}/admin/realms/{REALM}{path}", headers=self.headers)
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode())

    def post(self, path: str, payload) -> int:
        request = urllib.request.Request(
            f"{BASE}/admin/realms/{REALM}{path}",
            data=json.dumps(payload).encode(),
            headers=self.headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.status
        except urllib.error.HTTPError as error:
            return error.code


def main() -> int:
    username = sys.argv[1] if len(sys.argv) > 1 else "petrova"
    api = Api()

    # Пользователь должен уже существовать: он появляется после первого
    # входа через SSO. Если его нет — синхронизация из LDAP ещё не прошла.
    users = api.get(f"/users?username={urllib.parse.quote(username)}")
    if not users:
        print(
            f"пользователь {username!r} не найден в realm {REALM}.\n"
            "Сначала войдите им через SSO (или дождитесь синхронизации из "
            "LDAP), затем повторите."
        )
        return 1
    user = users[0]
    print(f"пользователь: {user['username']} ({user['id'][:8]})")

    clients = api.get("/clients?clientId=realm-management")
    if not clients:
        print("клиент realm-management не найден — это не realm Keycloak?")
        return 1
    client = clients[0]

    roles = api.get(f"/clients/{client['id']}/roles")
    role = next((r for r in roles if r["name"] == "realm-admin"), None)
    if not role:
        print("роль realm-admin не найдена")
        return 1

    current = api.get(f"/users/{user['id']}/role-mappings/clients/{client['id']}")
    if any(r["name"] == "realm-admin" for r in current):
        print("права уже выданы — ничего не меняю")
        return 0

    status = api.post(
        f"/users/{user['id']}/role-mappings/clients/{client['id']}",
        [{"id": role["id"], "name": role["name"]}],
    )
    if status not in (200, 201, 204):
        print(f"не удалось выдать права: HTTP {status}")
        return 1

    print(f"выдано: realm-admin для {user['username']}")
    print(f"вход в консоль: {BASE}/admin/{REALM}/console/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
