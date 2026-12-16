"use client";

import { useCallback, useEffect, useState } from "react";
import { useRouter } from "next/navigation";

import { getApiUrl } from "@/utils/api";

type Preview = {
  html_content?: string | null;
  content?: Record<string, unknown> | null;
};

type Item = {
  id: string;
  kind: "design" | "prompt";
  title: string;
  prompt: string;
  description: string;
  generation_mode: string;
  n_slides: number;
  created_at: string;
  preview?: Preview | null;
};

type PresentationSummary = { id: string; title?: string | null; created_at?: string };

function previewText(preview?: Preview | null) {
  if (!preview) return "";
  if (preview.html_content) {
    return preview.html_content.replace(/<style[\s\S]*?<\/style>/g, "").replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
  }
  const content = preview.content ?? {};
  return Object.values(content)
    .filter((v) => typeof v === "string")
    .join(" · ")
    .slice(0, 200);
}

export default function LocalGalleryPage() {
  const router = useRouter();
  const [items, setItems] = useState<Item[]>([]);
  const [presentations, setPresentations] = useState<PresentationSummary[]>([]);
  const [tab, setTab] = useState<"all" | "design" | "prompt">("all");
  const [sourceId, setSourceId] = useState("");
  const [kind, setKind] = useState<"design" | "prompt">("design");
  const [promptTitle, setPromptTitle] = useState("");
  const [promptText, setPromptText] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    const res = await fetch(getApiUrl("/api/v1/ppt/local-gallery/items"), { credentials: "include" });
    if (res.ok) setItems((await res.json()) as Item[]);
    else setError("Impossible de charger la galerie (" + res.status + ")");
  }, []);

  useEffect(() => {
    void load();
    fetch(getApiUrl("/api/v1/ppt/presentation/all"), { credentials: "include" })
      .then((r) => (r.ok ? r.json() : []))
      .then((list) => {
        const arr = Array.isArray(list) ? list : [];
        setPresentations(arr.map((p: any) => ({ id: p.id, title: p.title, created_at: p.created_at })));
        if (arr[0]?.id) setSourceId(arr[0].id);
      })
      .catch(() => undefined);
  }, [load]);

  const saveFromPresentation = async () => {
    if (!sourceId) return;
    setError(null);
    const res = await fetch(getApiUrl("/api/v1/ppt/local-gallery/items/from-presentation"), {
      method: "POST",
      credentials: "include",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ presentation_id: sourceId, kind }),
    });
    if (!res.ok) {
      const data = await res.json().catch(() => null);
      setError(typeof data?.detail === "string" ? data.detail : "Enregistrement impossible (" + res.status + ")");
      return;
    }
    setMessage(kind === "design" ? "Design ajouté à la galerie." : "Prompt ajouté à la galerie.");
    void load();
  };

  const savePrompt = async () => {
    if (!promptTitle.trim() || !promptText.trim()) return;
    const res = await fetch(getApiUrl("/api/v1/ppt/local-gallery/items/prompt"), {
      method: "POST",
      credentials: "include",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ title: promptTitle.trim(), prompt: promptText.trim() }),
    });
    if (res.ok) {
      setPromptTitle("");
      setPromptText("");
      setMessage("Prompt ajouté.");
      void load();
    } else setError("Enregistrement impossible (" + res.status + ")");
  };

  const openDesign = async (item: Item) => {
    const res = await fetch(getApiUrl("/api/v1/ppt/local-gallery/items/" + item.id + "/instantiate"), {
      method: "POST",
      credentials: "include",
    });
    if (!res.ok) {
      setError("Ouverture impossible (" + res.status + ")");
      return;
    }
    const data = (await res.json()) as { edit_path: string };
    router.push(data.edit_path);
  };

  const remove = async (item: Item) => {
    const res = await fetch(getApiUrl("/api/v1/ppt/local-gallery/items/" + item.id), {
      method: "DELETE",
      credentials: "include",
    });
    if (res.ok || res.status === 204) void load();
  };

  const visible = items.filter((i) => tab === "all" || i.kind === tab);

  return (
    <main className="mx-auto w-full max-w-6xl px-6 py-10 font-syne">
      <h1 className="text-2xl font-medium text-[#101323]">Galerie locale</h1>
      <p className="mt-2 text-sm text-slate-600">
        Tes designs et prompts, enregistrés sur ton serveur à partir de tes propres présentations.
      </p>

      <section className="mt-6 grid grid-cols-1 gap-4 md:grid-cols-2">
        <div className="rounded-xl border border-[#EDEEEF] p-4">
          <p className="text-sm font-medium">Ajouter depuis une présentation</p>
          <select
            value={sourceId}
            onChange={(e) => setSourceId(e.target.value)}
            className="mt-2 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
          >
            {presentations.map((p) => (
              <option key={p.id} value={p.id}>
                {p.title || "Sans titre"}
              </option>
            ))}
          </select>
          <div className="mt-2 flex items-center gap-3 text-sm">
            <label className="flex items-center gap-1">
              <input type="radio" checked={kind === "design"} onChange={() => setKind("design")} /> Design
            </label>
            <label className="flex items-center gap-1">
              <input type="radio" checked={kind === "prompt"} onChange={() => setKind("prompt")} /> Prompt
            </label>
            <button
              type="button"
              onClick={saveFromPresentation}
              disabled={!sourceId}
              className="ml-auto rounded-full bg-[#7A5AF8] px-4 py-1.5 text-sm text-white disabled:opacity-50"
            >
              Ajouter
            </button>
          </div>
        </div>
        <div className="rounded-xl border border-[#EDEEEF] p-4">
          <p className="text-sm font-medium">Nouveau prompt</p>
          <input
            value={promptTitle}
            onChange={(e) => setPromptTitle(e.target.value)}
            placeholder="Titre"
            className="mt-2 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
          />
          <textarea
            value={promptText}
            onChange={(e) => setPromptText(e.target.value)}
            placeholder="Texte du prompt"
            rows={2}
            className="mt-2 w-full rounded border border-[#EDEEEF] px-2 py-1 text-sm"
          />
          <button
            type="button"
            onClick={savePrompt}
            className="mt-2 rounded-full bg-[#7A5AF8] px-4 py-1.5 text-sm text-white"
          >
            Enregistrer le prompt
          </button>
        </div>
      </section>

      {message && <p className="mt-4 text-sm text-green-700">{message}</p>}
      {error && <p className="mt-4 rounded-lg bg-red-50 px-4 py-2 text-sm text-red-700">{error}</p>}

      <div className="mt-8 flex gap-2 text-sm">
        {(["all", "design", "prompt"] as const).map((t) => (
          <button
            key={t}
            type="button"
            onClick={() => setTab(t)}
            className={"rounded-full border px-3 py-1 " + (tab === t ? "border-[#7A5AF8] text-[#5146E5]" : "border-[#EDEEEF]")}
          >
            {t === "all" ? "Tout" : t === "design" ? "Designs" : "Prompts"}
          </button>
        ))}
      </div>

      {visible.length === 0 ? (
        <p className="mt-6 text-sm text-slate-500">Aucun élément pour l&apos;instant.</p>
      ) : (
        <ul className="mt-4 grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-3">
          {visible.map((item) => (
            <li key={item.id} className="flex flex-col rounded-xl border border-[#EDEEEF] p-4">
              <div className="flex aspect-video items-center justify-center overflow-hidden rounded-lg bg-[#F6F6F9]">
                {item.kind === "design" && item.preview?.html_content ? (
                  <iframe
                    title={item.title}
                    sandbox=""
                    srcDoc={"<!doctype html><html><head><style>html,body{margin:0;width:1280px;height:720px;overflow:hidden}</style></head><body>" + item.preview.html_content + "</body></html>"}
                    style={{ width: 1280, height: 720, border: 0, transform: "scale(0.25)", transformOrigin: "top left", flexShrink: 0, alignSelf: "flex-start" }}
                  />
                ) : (
                  <p className="line-clamp-5 px-3 text-xs text-slate-600">
                    {item.kind === "prompt" ? item.prompt : previewText(item.preview)}
                  </p>
                )}
              </div>
              <p className="mt-3 text-sm font-medium">{item.title}</p>
              <p className="text-xs text-slate-500">
                {item.kind === "design" ? "Design · " + item.n_slides + " slides · " + item.generation_mode : "Prompt"}
              </p>
              {item.kind === "prompt" && <p className="mt-1 line-clamp-3 text-xs text-slate-600">{item.prompt}</p>}
              <div className="mt-3 flex flex-wrap gap-2 text-xs">
                {item.kind === "design" ? (
                  <button type="button" onClick={() => openDesign(item)} className="rounded-full bg-[#7A5AF8] px-3 py-1 text-white">
                    Créer une copie éditable
                  </button>
                ) : (
                  <button
                    type="button"
                    onClick={() => router.push("/upload?prompt=" + encodeURIComponent(item.prompt))}
                    className="rounded-full bg-[#7A5AF8] px-3 py-1 text-white"
                  >
                    Utiliser ce prompt
                  </button>
                )}
                <button type="button" onClick={() => remove(item)} className="rounded-full border border-[#EDEEEF] px-3 py-1">
                  Supprimer
                </button>
              </div>
            </li>
          ))}
        </ul>
      )}
    </main>
  );
}
