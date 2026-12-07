"""Проверка без iPhone: делает то же, что приложение. python phone_sim.py "<pult://...>" [state.json]"""
import asyncio, json, sys, urllib.parse
from pathlib import Path
import websockets, e2e

async def main(uri, keyfile):
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(uri).query))
    kf = Path(keyfile)
    sk = e2e.load_priv(e2e.b64d(kf.read_text())) if kf.exists() else e2e.new_key()
    kf.write_text(e2e.b64e(e2e.priv_bytes(sk)))
    async with websockets.connect(f"{q['u']}/v1/ph/{q['r']}", max_size=2**21) as ws:
        hello = json.loads(await ws.recv()); print("relay:", hello)
        while not hello.get("pc"):
            hello = json.loads(await ws.recv())
            hello["pc"] = hello.get("on")
        msg, e, n = e2e.hello(sk)
        await ws.send(json.dumps(msg))
        hi = json.loads(await ws.recv())
        s = e2e.Session(sk, e2e.b64d(q["k"]), e, e2e.b64d(hi["e"]), n, e2e.b64d(hi["n"]), is_pc=False)
        ready = s.open(await ws.recv()); print("ready:", ready)
        if not ready["paired"]:
            await ws.send(s.seal({"t": "pair", "o": q["o"], "name": "тест-телефон"}))
            print("pair:", s.open(await ws.recv()))
        await ws.send(s.seal({"id": 1, "m": "GET", "p": "/api/chats"}))
        r = s.open(await ws.recv()); print("chats:", r["s"], r.get("j", "")[:200])
        await ws.send(s.seal({"id": 2, "m": "GET", "p": "/api/vault"}))
        print("vault:", s.open(await ws.recv()))
        await ws.send(s.seal({"id": 3, "m": "EVENTS", "p": "/api/events?w=simtest"}))
        print("event:", s.open(await ws.recv())["ev"][:150])

asyncio.run(main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "sim_key.txt"))
