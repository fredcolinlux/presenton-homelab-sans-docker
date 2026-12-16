"use client";

import { useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { FileUp, Loader2 } from "lucide-react";

import { getApiUrl } from "@/utils/api";

type ImportResult = {
  id: string;
  title: string;
  n_slides: number;
  source_width: number;
  source_height: number;
  fonts_used: string[];
  fonts_linked: string[];
  edit_path: string;
};

type FontCheck = {
  available_fonts?: { name?: string }[];
  unavailable_fonts?: { name?: string }[];
};

const fontNames = (list?: { name?: string }[]) =>
  (list ?? []).map((f) => f?.name ?? "").filter(Boolean);

export default function ImportPptxPage() {
  const router = useRouter();
  const inputRef = useRef<HTMLInputElement | null>(null);
  const [file, setFile] = useState<File | null>(null);
  const [title, setTitle] = useState("");
  const [checking, setChecking] = useState(false);
  const [importing, setImporting] = useState(false);
  const [fontCheck, setFontCheck] = useState<FontCheck | null>(null);
  const [uploadedFonts, setUploadedFonts] = useState<string[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [result, setResult] = useState<ImportResult | null>(null);

  const pickFile = (next: File | null) => {
    setFile(next);
    setFontCheck(null);
    setUploadedFonts([]);
    setError(null);
    setResult(null);
  };

  const checkFonts = async () => {
    if (!file) return;
    setChecking(true);
    setError(null);
    try {
      const form = new FormData();
      form.append("pptx_file", file);
      const res = await fetch(getApiUrl("/api/v1/ppt/fonts/check"), {
        method: "POST",
        body: form,
        credentials: "include",
      });
      if (!res.ok) throw new Error("La vérification des polices a échoué (" + res.status + ")");
      setFontCheck((await res.json()) as FontCheck);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setChecking(false);
    }
  };

  const uploadFont = async (fontFile: File) => {
    setError(null);
    const form = new FormData();
    form.append("font_file", fontFile);
    const res = await fetch(getApiUrl("/api/v1/ppt/fonts/upload"), {
      method: "POST",
      body: form,
      credentials: "include",
    });
    if (!res.ok) {
      setError("Envoi de la police impossible (" + res.status + ")");
      return;
    }
    const data = (await res.json()) as { font_name?: string };
    setUploadedFonts((prev) => [...prev, data.font_name ?? fontFile.name]);
  };

  const importFile = async () => {
    if (!file) return;
    setImporting(true);
    setError(null);
    try {
      const form = new FormData();
      form.append("pptx_file", file);
      if (title.trim()) form.append("title", title.trim());
      const res = await fetch(getApiUrl("/api/v1/ppt/pptx-import/import"), {
        method: "POST",
        body: form,
        credentials: "include",
      });
      const data = await res.json().catch(() => null);
      if (!res.ok) {
        const detail = data?.detail;
        throw new Error(typeof detail === "string" ? detail : "Import impossible (" + res.status + ")");
      }
      const imported = data as ImportResult;
      setResult(imported);
      router.push(imported.edit_path);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setImporting(false);
    }
  };

  const missing = fontNames(fontCheck?.unavailable_fonts);
  const available = fontNames(fontCheck?.available_fonts);

  return (
    <main className="mx-auto w-full max-w-3xl px-6 py-10 font-syne">
      <h1 className="text-2xl font-medium text-[#101323]">Importer un PPTX pour l&apos;éditer avec l&apos;IA</h1>
      <p className="mt-2 text-sm text-slate-600">
        Le fichier PowerPoint est converti localement en présentation éditable. Tu peux ensuite modifier
        les slides directement ou demander des changements à l&apos;assistant IA (modèle local).
      </p>

      <section
        className="mt-8 flex cursor-pointer flex-col items-center justify-center rounded-2xl border-2 border-dashed border-[#D9D6FE] bg-[#FAFAFF] px-6 py-12 text-center"
        onClick={() => inputRef.current?.click()}
        onDragOver={(e) => e.preventDefault()}
        onDrop={(e) => {
          e.preventDefault();
          const dropped = e.dataTransfer.files?.[0];
          if (dropped) pickFile(dropped);
        }}
      >
        <FileUp className="h-8 w-8 text-[#7A5AF8]" />
        <p className="mt-3 text-sm text-slate-700">
          {file ? file.name : "Glisse un fichier .pptx ici, ou clique pour le choisir"}
        </p>
        <input
          ref={inputRef}
          type="file"
          accept=".pptx"
          className="hidden"
          onChange={(e) => pickFile(e.target.files?.[0] ?? null)}
        />
      </section>

      {file && (
        <section className="mt-6 space-y-4">
          <label className="block text-sm text-slate-700">
            Titre (facultatif)
            <input
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              className="mt-1 w-full rounded-lg border border-[#EDEEEF] px-3 py-2 text-sm"
              placeholder="Titre de la présentation"
            />
          </label>

          <div className="flex flex-wrap gap-3">
            <button
              type="button"
              onClick={checkFonts}
              disabled={checking}
              className="rounded-full border border-[#D9D6FE] px-4 py-2 text-sm text-[#5146E5] disabled:opacity-50"
            >
              {checking ? "Vérification…" : "Vérifier les polices"}
            </button>
            <button
              type="button"
              onClick={importFile}
              disabled={importing}
              className="inline-flex items-center gap-2 rounded-full bg-[#7A5AF8] px-5 py-2 text-sm text-white disabled:opacity-50"
            >
              {importing && <Loader2 className="h-4 w-4 animate-spin" />}
              {importing ? "Import en cours…" : "Importer et ouvrir l'éditeur"}
            </button>
          </div>

          {fontCheck && (
            <div className="rounded-xl border border-[#EDEEEF] p-4 text-sm">
              <p>
                <span className="font-medium">Polices disponibles :</span>{" "}
                {available.length ? available.join(", ") : "aucune détectée"}
              </p>
              <p className="mt-1">
                <span className="font-medium">Polices manquantes :</span>{" "}
                {missing.length ? missing.join(", ") : "aucune"}
              </p>
              {missing.length > 0 && (
                <label className="mt-3 inline-block cursor-pointer rounded-full border border-[#D9D6FE] px-3 py-1 text-xs text-[#5146E5]">
                  Envoyer un fichier de police (.ttf, .otf)
                  <input
                    type="file"
                    accept=".ttf,.otf,.woff,.woff2"
                    className="hidden"
                    onChange={(e) => {
                      const f = e.target.files?.[0];
                      if (f) void uploadFont(f);
                    }}
                  />
                </label>
              )}
              {uploadedFonts.length > 0 && (
                <p className="mt-2 text-xs text-green-700">Polices ajoutées : {uploadedFonts.join(", ")}</p>
              )}
            </div>
          )}
        </section>
      )}

      {error && <p className="mt-4 rounded-lg bg-red-50 px-4 py-2 text-sm text-red-700">{error}</p>}
      {result && (
        <p className="mt-4 text-sm text-green-700">
          Import réussi : {result.title} ({result.n_slides} slides). Ouverture de l&apos;éditeur…
        </p>
      )}
    </main>
  );
}
