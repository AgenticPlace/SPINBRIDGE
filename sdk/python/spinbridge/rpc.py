"""spinbridge/rpc.py — a tiny JSON-RPC client over httpx (pattern: spintrade middleware/dex.py::_rpc)."""

from __future__ import annotations

from typing import Any

import httpx


class RpcError(RuntimeError):
    pass


class JsonRpc:
    def __init__(self, url: str, *, http: httpx.Client | None = None, timeout: float = 15.0) -> None:
        self.url = url
        self._http = http or httpx.Client(timeout=timeout)
        self._id = 0

    def call(self, method: str, params: list[Any]) -> Any:
        self._id += 1
        r = self._http.post(self.url, json={"jsonrpc": "2.0", "id": self._id, "method": method, "params": params})
        if r.status_code >= 400:
            raise RpcError(f"HTTP {r.status_code} from {self.url}")
        j = r.json()
        if "error" in j and j["error"]:
            raise RpcError(str(j["error"]))
        return j.get("result")

    def eth_call(self, to: str, data: str) -> str:
        return self.call("eth_call", [{"to": to, "data": data}, "latest"]) or "0x"

    def chain_id(self) -> int:
        return int(self.call("eth_chainId", []), 16)

    def block_number(self) -> int:
        return int(self.call("eth_blockNumber", []), 16)

    def get_code(self, address: str) -> str:
        return self.call("eth_getCode", [address, "latest"]) or "0x"

    def get_logs(self, address: str, topics: list[str | None], from_block: int | str = 0, to_block: str = "latest") -> list[dict]:
        fb = hex(from_block) if isinstance(from_block, int) else from_block
        return self.call("eth_getLogs", [{"address": address, "topics": topics, "fromBlock": fb, "toBlock": to_block}]) or []

    def receipt(self, tx_hash: str) -> dict | None:
        return self.call("eth_getTransactionReceipt", [tx_hash])
