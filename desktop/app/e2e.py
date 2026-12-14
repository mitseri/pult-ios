"""Сквозное шифрование ПК <-> телефон. Ретранслятор видит только шифр.

Рукопожатие (на каждое подключение):
  телефон -> ПК (открыто): {"t":"hi","v":1,"pk":<стат. ключ телефона>,"e":<разовый ключ>,"n":<16 байт>}
  ПК -> телефон (открыто): {"t":"hi","v":1,"e":<разовый ключ ПК>,"n":<16 байт>}
  ikm = X25519(стат.телефон, стат.ПК) || X25519(разовый телефон, разовый ПК)
  HKDF-SHA256(ikm, salt = n_тел || n_пк, info = "pult/1", 64 байта) -> k_тел→пк (32) | k_пк→тел (32)
Кадр: {"c": base64(ChaCha20-Poly1305)}, nonce = 4 нулевых байта + счётчик (8 байт, big endian), свой у каждой стороны.
Стат. ключ ПК телефон знает из QR — подменить ПК ретранслятор не может.
Те же примитивы есть в iOS CryptoKit (Curve25519.KeyAgreement, HKDF<SHA256>, ChaChaPoly).
"""
import base64
import json
import os

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

INFO = b"pult/1"


def b64e(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def b64d(s):
    s = str(s)
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def new_key():
    return X25519PrivateKey.generate()


def priv_bytes(k):
    return k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())


def pub_bytes(k):
    return k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def load_priv(b):
    return X25519PrivateKey.from_private_bytes(b)


def hello(static_priv=None):
    """Своя половина рукопожатия: (сообщение, разовый ключ, nonce)."""
    e, n = new_key(), os.urandom(16)
    msg = {"t": "hi", "v": 1, "e": b64e(pub_bytes(e)), "n": b64e(n)}
    if static_priv is not None:
        msg["pk"] = b64e(pub_bytes(static_priv))
    return msg, e, n


WINDOW = 64


class Session:
    """is_pc=True — сторона ПК. Ключи из рукопожатия, счётчики свои у каждой стороны."""

    def __init__(self, my_static, peer_static_pub, my_eph, peer_eph_pub, n_phone, n_pc, is_pc):
        ss = my_static.exchange(X25519PublicKey.from_public_bytes(peer_static_pub))
        ee = my_eph.exchange(X25519PublicKey.from_public_bytes(peer_eph_pub))
        okm = HKDF(hashes.SHA256(), 64, n_phone + n_pc, INFO).derive(ss + ee)
        k_up, k_down = okm[:32], okm[32:]
        self.tx = ChaCha20Poly1305(k_down if is_pc else k_up)
        self.rx = ChaCha20Poly1305(k_up if is_pc else k_down)
        self.ntx = 0
        self.nrx = 0
        self.skipped = set()

    @staticmethod
    def _nonce(i):
        return b"\0\0\0\0" + i.to_bytes(8, "big")

    def seal(self, obj):
        ct = self.tx.encrypt(self._nonce(self.ntx), json.dumps(obj, ensure_ascii=False).encode(), None)
        self.ntx += 1
        return json.dumps({"c": b64e(ct)})

    def open(self, frame):
        ct = b64d(json.loads(frame)["c"])
        # Телефон шлёт несколько запросов разом, и кадры могут обогнать друг друга. Принимаем номера
        # из небольшого окна вперёд и пропущенные раньше; каждый номер — один раз (повтор не пройдёт).
        for i in (self.nrx, *sorted(self.skipped), *range(self.nrx + 1, self.nrx + WINDOW)):
            try:
                pt = self.rx.decrypt(self._nonce(i), ct, None)
                break
            except InvalidTag:
                pass
        else:
            raise InvalidTag()          # чужой или повторный кадр
        if i >= self.nrx:
            self.skipped.update(range(self.nrx, i))
            self.nrx = i + 1
        self.skipped = {n for n in self.skipped if n != i and n >= self.nrx - WINDOW}
        return json.loads(pt)
