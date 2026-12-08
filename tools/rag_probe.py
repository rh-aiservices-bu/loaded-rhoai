#!/usr/bin/env python3
"""RAG canary (RHOAIENG-101811): upload a document into a Gen AI playground's vector store and confirm
its content comes back from retrieval. Runs INSIDE a playground OGX pod against its OpenAI-compatible
API on localhost:8321, so it needs no gateway token. Prints one RESULTS_JSON line.

This exercises ingestion + retrieval (inline sentence-transformers embeddings + pgvector), which is the
part RHOAIENG-101811 intermittently fails. The final pass-to-model step (/v1/responses with file_search)
goes through the dashboard BFF, which injects the user's MaaS token; a direct OGX call can't, so it is
out of scope here. Env: RAG_RUNS (default 3)."""
import json
import os
import time
import urllib.error
import urllib.request
import uuid

B = "http://localhost:8321/v1"


def req(path, data=None, method=None, ctype="application/json", raw=None):
    body = raw if raw is not None else (json.dumps(data).encode() if data is not None else None)
    headers = {"Content-Type": ctype} if body is not None else {}
    r = urllib.request.Request(B + path, data=body, method=method or ("POST" if body else "GET"), headers=headers)
    try:
        resp = urllib.request.urlopen(r, timeout=120)
        return resp.status, json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except Exception:
            return e.code, {}
    except Exception as e:
        return 0, {"error": str(e)[:150]}


def one_run():
    word = "ZEBRA-" + uuid.uuid4().hex[:6].upper()   # unique per run, so a stale store can't pass it
    doc = f"The loaded-rhoai RAG canary codeword is {word}. Remember this exact codeword.".encode()
    code, models = req("/models")
    emb = next((m["id"] for m in models.get("data", []) if m.get("custom_metadata", {}).get("model_type") == "embedding"), None)
    if not emb:
        return False, f"no embedding model (/models {code})"
    bound = "----lr" + uuid.uuid4().hex
    mp = b"\r\n".join([("--" + bound).encode(), b'Content-Disposition: form-data; name="purpose"\r\n', b"assistants",
                       ("--" + bound).encode(),
                       b'Content-Disposition: form-data; name="file"; filename="canary.txt"\r\nContent-Type: text/plain\r\n', doc,
                       ("--" + bound + "--").encode()]) + b"\r\n"
    code, r = req("/files", raw=mp, ctype="multipart/form-data; boundary=" + bound, method="POST")
    if code not in (200, 201):
        return False, f"upload {code}"
    fid = r["id"]
    code, r = req("/vector_stores", {"name": "lr-rag-canary", "file_ids": [fid], "embedding_model": emb})
    if code not in (200, 201):
        return False, f"vector_store {code}"
    vs = r["id"]
    try:
        for _ in range(20):
            code, r = req(f"/vector_stores/{vs}")
            fc = r.get("file_counts") or {}
            if fc.get("completed", 0) >= 1 or fc.get("failed", 0) >= 1:
                break
            time.sleep(3)
        if (r.get("file_counts") or {}).get("completed", 0) < 1:
            return False, f"ingest incomplete: {r.get('file_counts')}"
        code, r = req(f"/vector_stores/{vs}/search", {"query": "What is the loaded-rhoai RAG canary codeword?", "max_num_results": 3})
        return (code == 200 and word in json.dumps(r)), ("ok" if (code == 200 and word in json.dumps(r)) else f"search {code} no-content")
    finally:
        req(f"/vector_stores/{vs}", method="DELETE")
        req(f"/files/{fid}", method="DELETE")


def main():
    runs = int(os.environ.get("RAG_RUNS", "3"))
    ok, details = 0, []
    for _ in range(runs):
        good, detail = one_run()
        ok += 1 if good else 0
        details.append(detail)
    print("RESULTS_JSON " + json.dumps({"runs": runs, "retrieved": ok, "ratio": round(ok / runs, 3) if runs else 0, "details": details}))


if __name__ == "__main__":
    main()
