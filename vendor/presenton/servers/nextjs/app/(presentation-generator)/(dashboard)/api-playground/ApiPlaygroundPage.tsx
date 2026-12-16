"use client";

import { useEffect, useMemo, useState } from "react";

type Operation = {
  key: string;
  method: string;
  path: string;
  summary: string;
  tag: string;
  parameters: { name: string; in: string; required?: boolean; schema?: { type?: string } }[];
  bodyKind: "none" | "json" | "multipart";
  bodyExample: string;
};

const METHODS = ["get", "post", "put", "patch", "delete"];

function resolveRef(spec: any, schema: any, depth = 0): any {
  if (!schema || depth > 6) return schema;
  if (schema.$ref) {
    const name = String(schema.$ref).split("/").pop() ?? "";
    return resolveRef(spec, spec?.components?.schemas?.[name], depth + 1);
  }
  return schema;
}

function exampleFor(spec: any, schema: any, depth = 0): any {
  schema = resolveRef(spec, schema, depth);
  if (!schema || depth > 5) return null;
  if (schema.example !== undefined) return schema.example;
  if (schema.default !== undefined) return schema.default;
  if (Array.isArray(schema.anyOf)) {
    const candidate = schema.anyOf.find((s: any) => s.type !== "null") ?? schema.anyOf[0];
    return exampleFor(spec, candidate, depth + 1);
  }
  if (schema.enum) return schema.enum[0];
  switch (schema.type) {
    case "object": {
      const out: Record<string, unknown> = {};
      for (const [key, value] of Object.entries(schema.properties ?? {})) {
        out[key] = exampleFor(spec, value, depth + 1);
      }
      return out;
    }
    case "array":
      return [exampleFor(spec, schema.items, depth + 1)];
    case "integer":
    case "number":
      return 0;
    case "boolean":
      return false;
    case "string":
      return schema.format === "uuid" ? "00000000-0000-0000-0000-000000000000" : "";
    default:
      return null;
  }
}

function listOperations(spec: any): Operation[] {
  const ops: Operation[] = [];
  for (const [path, item] of Object.entries<any>(spec?.paths ?? {})) {
    for (const method of METHODS) {
      const op = item?.[method];
      if (!op) continue;
      const content = op.requestBody?.content ?? {};
      let bodyKind: Operation["bodyKind"] = "none";
      let bodyExample = "";
      if (content["application/json"]) {
        bodyKind = "json";
        bodyExample = JSON.stringify(exampleFor(spec, content["application/json"].schema), null, 2);
      } else if (content["multipart/form-data"]) {
        bodyKind = "multipart";
      }
      ops.push({
        key: method.toUpperCase() + " " + path,
        method: method.toUpperCase(),
        path,
        summary: op.summary ?? "",
        tag: op.tags?.[0] ?? "autre",
        parameters: op.parameters ?? [],
        bodyKind,
        bodyExample,
      });
    }
  }
  return ops.sort((a, b) => a.key.localeCompare(b.key));
}

function shellQuote(value: string) {
  return "'" + value.replace(/'/g, "'\\''") + "'";
}

export default function ApiPlaygroundPage() {
  const [ops, setOps] = useState<Operation[]>([]);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [filter, setFilter] = useState("");
  const [selectedKey, setSelectedKey] = useState("");
  const [pathValues, setPathValues] = useState<Record<string, string>>({});
  const [queryValues, setQueryValues] = useState<Record<string, string>>({});
  const [body, setBody] = useState("");
  const [files, setFiles] = useState<Record<string, File | null>>({});
  const [fields, setFields] = useState("");
  const [apiKey, setApiKey] = useState("");
  const [response, setResponse] = useState<{ status: number; ms: number; text: string } | null>(null);
  const [sending, setSending] = useState(false);
  const [origin, setOrigin] = useState("http://localhost:5001");

  useEffect(() => {
    setOrigin(window.location.origin);
    fetch("/openapi.json", { credentials: "include" })
      .then(async (res) => {
        if (!res.ok) throw new Error("Impossible de lire /openapi.json (" + res.status + ")");
        return res.json();
      })
      .then((spec) => {
        const list = listOperations(spec);
        setOps(list);
        const preferred = list.find((o) => o.key === "POST /api/v1/ppt/presentation/generate") ?? list[0];
        if (preferred) selectOperation(preferred);
      })
      .catch((e) => setLoadError(e instanceof Error ? e.message : String(e)));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const selected = ops.find((o) => o.key === selectedKey) ?? null;

  function selectOperation(op: Operation) {
    setSelectedKey(op.key);
    setPathValues({});
    setQueryValues({});
    setBody(op.bodyExample);
    setFiles({});
    setFields("");
    setResponse(null);
  }

  const filtered = useMemo(() => {
    const f = filter.trim().toLowerCase();
    return f ? ops.filter((o) => (o.key + " " + o.summary).toLowerCase().includes(f)) : ops;
  }, [ops, filter]);

  const builtPath = useMemo(() => {
    if (!selected) return "";
    let path = selected.path.replace(/\{([^}]+)\}/g, (_, name) =>
      encodeURIComponent(pathValues[name] ?? "{" + name + "}"),
    );
    const query = new URLSearchParams();
    for (const p of selected.parameters.filter((p) => p.in === "query")) {
      const v = queryValues[p.name];
      if (v !== undefined && v !== "") query.append(p.name, v);
    }
    const qs = query.toString();
    return qs ? path + "?" + qs : path;
  }, [selected, pathValues, queryValues]);

  const multipartFields = useMemo(() => {
    const out: Record<string, string> = {};
    for (const line of fields.split("\n")) {
      const i = line.indexOf("=");
      if (i > 0) out[line.slice(0, i).trim()] = line.slice(i + 1);
    }
    return out;
  }, [fields]);

  const curlExample = useMemo(() => {
    if (!selected) return "";
    const lines = ["curl -X " + selected.method + " " + shellQuote(origin + builtPath)];
    if (apiKey) lines.push("  -H " + shellQuote("Authorization: Bearer " + apiKey));
    else lines.push("  -b cookies.txt   # ou connecte-toi d'abord et réutilise le cookie de session");
    if (selected.bodyKind === "json") {
      lines.push("  -H 'Content-Type: application/json'");
      lines.push("  -d " + shellQuote(body || "{}"));
    } else if (selected.bodyKind === "multipart") {
      for (const name of Object.keys(files)) {
        const f = files[name];
        if (f) lines.push("  -F " + shellQuote(name + "=@" + f.name));
      }
      for (const [k, v] of Object.entries(multipartFields)) lines.push("  -F " + shellQuote(k + "=" + v));
    }
    return lines.join(" \\\n");
  }, [selected, origin, builtPath, apiKey, body, files, multipartFields]);

  const pythonExample = useMemo(() => {
    if (!selected) return "";
    const lines = ["import requests", "", "BASE_URL = " + JSON.stringify(origin)];
    if (apiKey) lines.push("headers = {" + JSON.stringify("Authorization") + ": " + JSON.stringify("Bearer " + apiKey) + "}");
    else lines.push("headers = {}  # ou utilise une clé API si ton installation en fournit une");
    lines.push("");
    const args = ["BASE_URL + " + JSON.stringify(builtPath), "headers=headers"];
    if (selected.bodyKind === "json") {
      let parsed = "{}";
      try {
        parsed = JSON.stringify(JSON.parse(body || "{}"));
      } catch {
        parsed = JSON.stringify(body);
      }
      args.push("json=json.loads(" + JSON.stringify(parsed) + ")");
      lines.splice(1, 0, "import json");
    } else if (selected.bodyKind === "multipart") {
      const fileArgs = Object.entries(files)
        .filter(([, f]) => f)
        .map(([name, f]) => JSON.stringify(name) + ": open(" + JSON.stringify(f!.name) + ", 'rb')");
      args.push("files={" + fileArgs.join(", ") + "}");
      if (Object.keys(multipartFields).length) args.push("data=" + JSON.stringify(multipartFields));
    }
    lines.push("response = requests." + selected.method.toLowerCase() + "(" + args.join(", ") + ")");
    lines.push("print(response.status_code)");
    lines.push("print(response.text)");
    return lines.join("\n");
  }, [selected, origin, builtPath, apiKey, body, files, multipartFields]);

  const send = async () => {
    if (!selected) return;
    setSending(true);
    setResponse(null);
    const started = performance.now();
    try {
      const headers: Record<string, string> = {};
      if (apiKey) headers["Authorization"] = "Bearer " + apiKey;
      const init: RequestInit = { method: selected.method, headers, credentials: "include" };
      if (selected.bodyKind === "json" && selected.method !== "GET") {
        JSON.parse(body || "{}");
        headers["Content-Type"] = "application/json";
        init.body = body || "{}";
      } else if (selected.bodyKind === "multipart") {
        const form = new FormData();
        for (const [name, f] of Object.entries(files)) if (f) form.append(name, f);
        for (const [k, v] of Object.entries(multipartFields)) form.append(k, v);
        init.body = form;
      }
      const res = await fetch(builtPath, init);
      const text = await res.text();
      let pretty = text;
      try {
        pretty = JSON.stringify(JSON.parse(text), null, 2);
      } catch {
        /* keep raw text */
      }
      setResponse({ status: res.status, ms: Math.round(performance.now() - started), text: pretty });
    } catch (e) {
      setResponse({ status: 0, ms: Math.round(performance.now() - started), text: e instanceof Error ? e.message : String(e) });
    } finally {
      setSending(false);
    }
  };

  const multipartFileFields = selected?.bodyKind === "multipart" ? ["files", "file", "pptx_file"] : [];

  return (
    <main className="mx-auto w-full max-w-6xl px-6 py-10 font-syne">
      <h1 className="text-2xl font-medium text-[#101323]">API Playground local</h1>
      <p className="mt-2 text-sm text-slate-600">
        Construis une requête vers l&apos;API locale, teste-la et copie l&apos;exemple curl ou Python.
        La liste des routes vient de <code>/openapi.json</code> servi par ton propre serveur.
      </p>
      {loadError && <p className="mt-4 rounded-lg bg-red-50 px-4 py-2 text-sm text-red-700">{loadError}</p>}

      <div className="mt-6 grid grid-cols-1 gap-6 lg:grid-cols-[320px_1fr]">
        <aside className="rounded-xl border border-[#EDEEEF] p-3">
          <input
            value={filter}
            onChange={(e) => setFilter(e.target.value)}
            placeholder="Filtrer les routes…"
            className="mb-2 w-full rounded-lg border border-[#EDEEEF] px-3 py-2 text-sm"
          />
          <ul className="max-h-[70vh] overflow-y-auto text-xs">
            {filtered.map((op) => (
              <li key={op.key}>
                <button
                  type="button"
                  onClick={() => selectOperation(op)}
                  className={"w-full rounded px-2 py-1 text-left hover:bg-[#F8F8FA] " + (op.key === selectedKey ? "bg-[#F3F0FF] text-[#5146E5]" : "")}
                >
                  <span className="font-semibold">{op.method}</span> {op.path}
                </button>
              </li>
            ))}
          </ul>
        </aside>

        <section className="space-y-4">
          {selected && (
            <>
              <div className="rounded-xl border border-[#EDEEEF] p-4">
                <p className="text-sm font-medium">{selected.key}</p>
                {selected.summary && <p className="text-xs text-slate-500">{selected.summary}</p>}

                {selected.parameters.filter((p) => p.in === "path").map((p) => (
                  <label key={p.name} className="mt-3 block text-xs">
                    Paramètre de chemin : {p.name}
                    <input
                      value={pathValues[p.name] ?? ""}
                      onChange={(e) => setPathValues({ ...pathValues, [p.name]: e.target.value })}
                      className="mt-1 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
                    />
                  </label>
                ))}
                {selected.parameters.filter((p) => p.in === "query").map((p) => (
                  <label key={p.name} className="mt-3 block text-xs">
                    Paramètre de requête : {p.name}{p.required ? " *" : ""}
                    <input
                      value={queryValues[p.name] ?? ""}
                      onChange={(e) => setQueryValues({ ...queryValues, [p.name]: e.target.value })}
                      className="mt-1 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
                    />
                  </label>
                ))}

                {selected.bodyKind === "json" && (
                  <label className="mt-3 block text-xs">
                    Corps JSON
                    <textarea
                      value={body}
                      onChange={(e) => setBody(e.target.value)}
                      rows={12}
                      className="mt-1 w-full rounded border border-[#EDEEEF] px-2 py-1 font-mono text-xs"
                    />
                  </label>
                )}
                {selected.bodyKind === "multipart" && (
                  <div className="mt-3 space-y-2 text-xs">
                    {multipartFileFields.map((name) => (
                      <label key={name} className="block">
                        Fichier (champ « {name} »)
                        <input
                          type="file"
                          className="mt-1 block"
                          onChange={(e) => setFiles({ ...files, [name]: e.target.files?.[0] ?? null })}
                        />
                      </label>
                    ))}
                    <label className="block">
                      Autres champs (un par ligne, nom=valeur)
                      <textarea
                        value={fields}
                        onChange={(e) => setFields(e.target.value)}
                        rows={3}
                        className="mt-1 w-full rounded border border-[#EDEEEF] px-2 py-1 font-mono text-xs"
                      />
                    </label>
                  </div>
                )}

                <label className="mt-3 block text-xs">
                  Clé API (facultatif, sinon la session du navigateur est utilisée)
                  <input
                    value={apiKey}
                    onChange={(e) => setApiKey(e.target.value)}
                    type="password"
                    className="mt-1 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
                  />
                </label>

                <p className="mt-3 break-all font-mono text-xs text-slate-600">{selected.method} {builtPath}</p>
                <button
                  type="button"
                  onClick={send}
                  disabled={sending}
                  className="mt-3 rounded-full bg-[#7A5AF8] px-5 py-2 text-sm text-white disabled:opacity-50"
                >
                  {sending ? "Envoi…" : "Envoyer la requête"}
                </button>
              </div>

              {response && (
                <div className="rounded-xl border border-[#EDEEEF] p-4">
                  <p className="text-sm font-medium">Réponse : HTTP {response.status} ({response.ms} ms)</p>
                  <pre className="mt-2 max-h-96 overflow-auto rounded bg-[#F8F8FA] p-3 text-xs">{response.text}</pre>
                </div>
              )}

              {[
                ["curl", curlExample],
                ["Python", pythonExample],
              ].map(([label, code]) => (
                <div key={label} className="rounded-xl border border-[#EDEEEF] p-4">
                  <div className="flex items-center justify-between">
                    <p className="text-sm font-medium">{label}</p>
                    <button
                      type="button"
                      onClick={() => navigator.clipboard?.writeText(code)}
                      className="rounded-full border border-[#D9D6FE] px-3 py-1 text-xs text-[#5146E5]"
                    >
                      Copier
                    </button>
                  </div>
                  <pre className="mt-2 overflow-auto rounded bg-[#F8F8FA] p-3 text-xs">{code}</pre>
                </div>
              ))}
            </>
          )}
        </section>
      </div>
    </main>
  );
}
