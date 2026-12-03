#!/usr/bin/env python3
"""Продлевает срок действия «фейковых» mobileprovision из Telegram-iOS.

Профили в build-system/fake-codesigning выписаны с ExpirationDate в прошлом,
а rules_apple отказывается собирать с просроченным профилем. Скрипт
перепаковывает каждый профиль: меняет ExpirationDate и заново подписывает
CMS-контейнер одноразовым самоподписанным сертификатом. Остальное содержимое
(идентификаторы, entitlements, сертификаты) не меняется.

Использование: refresh_profiles.py <папка fake-codesigning> <куда сохранить копию>
"""
import datetime
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

NEW_EXPIRATION = datetime.datetime(2036, 1, 1, 0, 0, 0)


def run(args):
    return subprocess.run(args, check=True, capture_output=True)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    tmp = tempfile.mkdtemp()
    key, crt = os.path.join(tmp, "k.pem"), os.path.join(tmp, "c.pem")
    run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
         "-keyout", key, "-out", crt, "-subj", "/CN=WleGram Fake", "-days", "3650"])

    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst)

    pdir = os.path.join(dst, "profiles")
    done = 0
    for name in sorted(os.listdir(pdir)):
        if not name.endswith(".mobileprovision"):
            continue
        path = os.path.join(pdir, name)
        raw = run(["openssl", "smime", "-inform", "der", "-verify", "-noverify",
                   "-in", path]).stdout
        data = plistlib.loads(raw)
        old = data.get("ExpirationDate")
        data["ExpirationDate"] = NEW_EXPIRATION

        plist_path = os.path.join(tmp, "p.plist")
        with open(plist_path, "wb") as f:
            f.write(plistlib.dumps(data, fmt=plistlib.FMT_XML))
        out_path = os.path.join(tmp, "out.mobileprovision")
        run(["openssl", "smime", "-sign", "-signer", crt, "-inkey", key,
             "-in", plist_path, "-outform", "der", "-nodetach", "-binary",
             "-out", out_path])

        # проверка: читается ли результат так же, как читает Make.py
        check = plistlib.loads(run(["openssl", "smime", "-inform", "der", "-verify",
                                    "-noverify", "-in", out_path]).stdout)
        if check.get("ExpirationDate") != NEW_EXPIRATION:
            raise RuntimeError("не удалось обновить " + name)
        if check["Entitlements"]["application-identifier"] != data["Entitlements"]["application-identifier"]:
            raise RuntimeError("содержимое профиля изменилось: " + name)
        shutil.copyfile(out_path, path)
        print("{}: {} -> {}".format(name, old, NEW_EXPIRATION))
        done += 1

    if done == 0:
        raise RuntimeError("профили не найдены в " + pdir)
    print("Профилей продлено:", done)


if __name__ == "__main__":
    main()
