// Local AI media tools, run on the host: MiniMax H3-Video clips, TRELLIS 3D models, and file
// transfer for the host's ComfyUI kit and Studio.
//
// Registers `generate_video` and `generate_3d` (Microsoft TRELLIS.2-4B, photo -> textured
// GLB), which call the host's job services over the tailnet:
//
//   POST <base>/video|3d/v1/jobs       -> submit, job id + queue pos
//   GET  <base>/video|3d/v1/jobs/<id>  -> poll status (position too)
//   GET  <base>/video/v1/jobs/<id>/video     -> finished MP4
//   GET  <base>/3d/v1/jobs/<id>/model        -> finished GLB
//
// plus comfy_download / comfy_upload and studio_upload / studio_download, which move files
// between this machine and the ComfyUI kit's and Studio's sealed jobs on the host.
//
// Pictures are made, edited, upscaled and reviewed with the ComfyUI kit (the `comfyui` MCP
// tools): the host's own image service, and with it generate_image, cancel_image,
// upscale_image and this plugin's review_image, was retired on 2026-12-19. The plugin keeps
// its id and folder name so installs update in place.
//
// Each service queues its jobs, so any number of clients can fire at once; each one sees its
// queue position here through context.progress; files land where the user asks (defaults
// ~/.local_ai/h3-video-mlx/out and ~/.local_ai/trellis-silicon/out on this machine).
// No local model, no Apple Silicon needed — this works the same on Windows.
//
// H3-Video jobs are long: one 5-second clip takes roughly 1.5-2.5 hours on
// the host and only 5-second clips are offered, so longer requests would
// exceed the host's 6-hour per-job timeout. Do not fire video jobs
// casually; confirm with the user before submitting one.
//
// The Local AI installer replaces __LOCAL_AI_BASE__ (host URL, e.g.
// https://<host>.<tailnet>.ts.net) and __LOCAL_AI_KEY__ (your mtr_ key) when
// it writes this file. With placeholders left in place the tools still
// register, but return a clear "not installed" message.
import { existsSync, lstatSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

import { Plugin } from "@opencode/plugin";

const BASE = "__LOCAL_AI_BASE__"; // e.g. https://host.tailnet.ts.net
const KEY = "__LOCAL_AI_KEY__";   // your mtr_... API key
const VID_API = `${BASE}/video`;
const T3D_API = `${BASE}/3d`;

// The data folder: ~/.local_ai since the rename (2026-12-22), ~/.mtplx before. The installer
// moves it and leaves ~/.mtplx as a link; one it could not move is used where it is.
const DATA_DIR = (() => {
  const now = path.join(os.homedir(), ".local_ai"), old = path.join(os.homedir(), ".mtplx");
  try { if (!existsSync(now) && lstatSync(old).isDirectory()) return old; } catch {}
  return now;
})();
const VID_OUT_DIR = path.join(DATA_DIR, "h3-video-mlx", "out");

const T3D_OUT_DIR = path.join(DATA_DIR, "trellis-silicon", "out");

const T3D_POLL_MS = 10000;
const T3D_TIMEOUT_MS = 2 * 60 * 60 * 1000; // queue + generation combined
const VID_POLL_MS = 60000;              // video jobs run for hours
const VID_TIMEOUT_MS = 7 * 60 * 60 * 1000; // outlasts the host's 6h job cap

const installed = !BASE.startsWith("__") && !KEY.startsWith("__");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// fetch with a JSON response; throws with the server's error message.
const request = async (url, init) => {
  const res = await fetch(url, init);
  if (!res.ok) {
    let detail = "";
    try {
      detail = (await res.json())?.error?.message || "";
    } catch {
      /* non-JSON error body */
    }
    throw new Error(`HTTP ${res.status}${detail ? `: ${detail}` : ""}`);
  }
  return res;
};

const jobStatus = async (api, jobId, signal) =>
  (
    await request(`${api}/v1/jobs/${jobId}`, {
      headers: { Authorization: `Bearer ${KEY}` },
      signal,
    })
  ).json();

// A blip (a dropped connection, the router restarting: no answer, or a 5xx/429) is retried with
// backoff until `deadline`; a refusal (another 4xx) is not. Before 2026-12-13 one blip during a
// long wait ended the tool call, and the clip that finished on the host was never saved (review Q3).
const isBlip = (e, signal) => {
  if (signal?.aborted) return false;
  const m = /^HTTP (\d+)/.exec(String(e?.message || ""));
  return !m || Number(m[1]) >= 500 || Number(m[1]) === 429;
};

const pollStatus = async (api, jobId, context, deadline) => {
  for (let wait = 2000; ; wait = Math.min(wait * 2, 60000)) {
    try {
      return await jobStatus(api, jobId, context.signal);
    } catch (e) {
      if (!isBlip(e, context.signal) || Date.now() + wait > deadline) throw e;
      try {
        await context.progress({ status: "Lost touch with the host; trying again…" });
      } catch {
        /* progress is best effort */
      }
      await sleep(wait);
    }
  }
};

// A finished job's file, with a few tries through blips.
const fetchResult = async (url, signal) => {
  for (let i = 0, wait = 2000; ; i++, wait *= 2) {
    try {
      const res = await request(url, { headers: { Authorization: `Bearer ${KEY}` }, signal });
      return Buffer.from(await res.arrayBuffer());
    } catch (e) {
      if (!isBlip(e, signal) || i >= 5) throw e;
      await sleep(wait);
    }
  }
};

const lostTouch = (api, jobId, e) =>
  `Lost touch with the Local AI host while waiting for job ${jobId} ` +
  `(${String(e?.message || e).slice(0, 200)}). The job keeps going there: check it ` +
  `later with GET ${api}/v1/jobs/${jobId}.`;

// Read a local image and inline it as base64 for the host service;
// returns { name, data_base64 }.
const inlineImage = async (filePath) => {
  const buf = await readFile(filePath);
  if (buf.length > 16 * 1024 * 1024) {
    throw new Error(`${filePath} is over the 16 MB per-image limit.`);
  }
  return { name: path.basename(filePath), data_base64: buf.toString("base64") };
};

// Where the finished file should be stored: `wantPath` is the user's
// output_path option ("" = default dir). Paths without a matching
// extension are treated as directories and get a generated file name.
const resolveOutput = (wantPath, defaultDir, prefix, ext) => {
  const want = wantPath
    ? path.resolve(os.homedir(), wantPath.replace(/^~/, os.homedir()))
    : "";
  const stamp = new Date().toISOString().replace(/[-:T]/g, "").slice(0, 14);
  const generated = `${prefix}-${stamp}-${Math.random().toString(36).slice(2, 6)}.${ext}`;
  if (!want) return path.join(defaultDir, generated);
  const asDir =
    want.endsWith("/") ||
    want.endsWith(path.sep) ||
    !want.toLowerCase().endsWith(`.${ext}`);
  return asDir ? path.join(want, generated) : want;
};

// ComfyUI kit results live on the host, sealed to your key. These two tools
// move files between this machine and the host's /comfy routes.
const COMFY_API = `${BASE}/comfy`;
const COMFY_OUT_DIR = path.join(DATA_DIR, "comfy-out");
const COMFY_HANDLE = /^(job|upload):([A-Za-z0-9-]{4,40})\/([^/\\]{1,200})$/;
// Studio (the host's MLX media tools at /studio/mcp: speech, sound, music, text in images, video).
// Its files work like the ComfyUI kit's: handles in, sealed results out (host STUDIO.md).
const STUDIO_API = `${BASE}/studio`;
const STUDIO_OUT_DIR = path.join(DATA_DIR, "studio-out");
const STUDIO_HANDLE = /^job:(?:st_)?([a-f0-9]{16})\/([A-Za-z0-9._-]{1,120})$/;
const safeName = (name) =>
  path.basename(String(name)).replace(/[^A-Za-z0-9._-]+/g, "_").slice(0, 120) || "file";
const comfyFetch = async (url, init = {}) =>
  request(url, {
    ...init,
    headers: { Authorization: `Bearer ${KEY}`, ...(init.headers || {}) },
  });

export default Plugin.define({
  id: "local-ai.image-generation",
  async setup(ctx) {
    await ctx.tool.transform((editor) => {
      editor.add({
        name: "generate_video",
        description:
          "Generate a short video clip (5 seconds, video + audio) with " +
          "MiniMax H3-Video, generated on the Local AI host over the tailnet. " +
          "Expensive: a full render takes roughly 1.5-2.5 h (plus queue " +
          "time). The render itself is hands-free: once submitted it runs on " +
          "the host, survives session restarts via the job id, and the user " +
          "never needs to babysit it. Recommended gates BEFORE the full " +
          "render: make a keyframe with the ComfyUI kit tools (e.g. a Qwen " +
          "Image workflow at the canvas size, 1344x768 for 16x9), check it " +
          "with the kit's review_image on its job:<id>/<file> handle " +
          "(artifacts, likeness), save it with comfy_download and pass that " +
          "path as `keyframe`; then optionally `preview: true` (~15-30 min " +
          "draft) to approve motion and identity-in-motion. If the user has " +
          "pre-approved, or says 'just run it', run those gates yourself " +
          "(decide from review_image's verdict) and report back at the end — " +
          "do not wait at each one. Only ask the user mid-flow when the " +
          "review verdict is bad and you need a new direction. Returns the " +
          "path of the saved MP4 (and a still of its first frame: to have " +
          "the host review it, send it with comfy_upload and pass the " +
          "upload:<id>/<file> handle to review_image).",
        input: {
          type: "object",
          properties: {
            prompt: {
              type: "string",
              description:
                "Describe the clip to generate, or the edit to apply when a keyframe is given. " +
                "Be concrete: subject, motion, camera, style, sound.",
            },
            canvas: {
              type: "string",
              enum: ["16x9", "9x16", "1x1", "4x3", "3x4"],
              description:
                "Aspect ratio. H3 is trained for a 768-pixel short edge, so " +
                "16x9 renders 1344x768 etc. Default 16x9.",
            },
            keyframe: {
              type: "string",
              description:
                "Optional absolute path to an image to animate. Provide when " +
                "the task is to animate an existing picture rather than a " +
                "fresh generation.",
            },
            keyframe_anchor: {
              type: "string",
              enum: ["first", "last"],
              description:
                "Whether the keyframe is the first or last frame of the clip. Default first.",
            },
            seed: {
              type: "integer",
              description: "Optional seed for reproducible output.",
            },
            preview: {
              type: "boolean",
              description:
                "Draft render on a half-size canvas (~15-30 min, still " +
                "queues behind running jobs) to approve motion, gait and " +
                "identity-in-motion before committing to the full render. " +
                "Draft-grade sharpness is expected — approve the clip, not " +
                "the pixels. Default false.",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the MP4. Absolute, or relative to the " +
                "home directory; ~ is expanded. If it names a directory (or " +
                "has no .mp4 extension), the file gets a generated name inside " +
                "it; if it ends in .mp4 it is used as the file name. " +
                "Default: ~/.local_ai/h3-video-mlx/out/.",
            },
          },
          required: ["prompt"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "Video generation is not configured: this plugin still holds the " +
                "__LOCAL_AI_BASE__/__LOCAL_AI_KEY__ placeholders. Run the Local AI client " +
                "installer, or edit ~/.config/opencode/plugins/local-ai-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }

          const body = {
            prompt: String(input.prompt),
            canvas: ["16x9", "9x16", "1x1", "4x3", "3x4"].includes(input.canvas)
              ? input.canvas
              : "16x9",
          };
          if (Number.isInteger(input.seed)) body.seed = input.seed;
          if (input.preview === true) body.preview = true;

          // Keyframe editing: inline the image as base64 for the host.
          if (typeof input.keyframe === "string" && input.keyframe.trim()) {
            const kfPath = path.resolve(
              os.homedir(),
              input.keyframe.trim().replace(/^~/, os.homedir()),
            );
            if (!existsSync(kfPath)) {
              return { content: `Keyframe image not found: ${kfPath}` };
            }
            try {
              body.keyframe = await inlineImage(kfPath);
            } catch (e) {
              return { content: String(e.message || e) };
            }
            body.keyframe_anchor =
              input.keyframe_anchor === "last" ? "last" : "first";
          }

          // 1. Submit the job.
          let job;
          try {
            const res = await request(`${VID_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the video job to the Local AI host (${VID_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the host's ` +
                "video service is running (`tailscale serve status` on the host).",
            };
          }

          // 2. Poll until done/failed; video jobs run for hours, so poll
          // coarsely and give up only after the host's own job timeout.
          let status = job;
          const deadline = Date.now() + VID_TIMEOUT_MS;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Job ${job.job_id} is still ${status.status} after ` +
                  `${VID_TIMEOUT_MS / 60000} minutes; check back with ` +
                  `GET ${VID_API}/v1/jobs/${job.job_id}.`,
              };
            }
            const pos =
              typeof status.position === "number" ? status.position : null;
            await context.progress({
              status:
                status.status === "running"
                  ? "H3-Video is generating your clip (expect ~2.5 h)…"
                  : `Waiting for H3-Video (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await sleep(VID_POLL_MS);
            try {
              status = await pollStatus(VID_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(VID_API, job.job_id, e) };
            }
          }

          if (status.status !== "done") {
            return {
              content: `Video job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }

          // 3. Download the MP4 to the requested path (default out dir).
          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            VID_OUT_DIR,
            "h3-video",
            "mp4",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${VID_API}/v1/jobs/${job.job_id}/video`, context.signal));

          // Companion first-frame PNG (host-extracted): a still a vision
          // model can check the clip with, instead of the whole MP4.
          let framePath = "";
          if (status.frame) {
            const cand = outPath.replace(/\.mp4$/i, "") + "-frame.png";
            try {
              const fRes = await fetch(
                `${VID_API}/v1/jobs/${job.job_id}/frame`,
                { headers: { Authorization: `Bearer ${KEY}` }, signal: context.signal },
              );
              if (fRes.ok) {
                await writeFile(cand, Buffer.from(await fRes.arrayBuffer()));
                framePath = cand;
              }
            } catch {
              /* frame is a convenience copy; the MP4 is the result */
            }
          }

          return {
            content:
              `Video saved to ${outPath} (${status.duration || 5}s, ` +
              `${status.canvas || "16x9"}` +
              (status.preview ? ", DRAFT preview: draft-grade sharpness " +
               "is expected — this approves motion, not final quality" : "") +
              `${Number.isInteger(status.seed) ? `, seed ${status.seed}` : ""}). ` +
              (framePath
                ? `First frame also saved to ${framePath} — read or attach ` +
                  "that PNG (not the MP4) if you need to look at the clip. "
                : "") +
              "Tell the user where the video is; do not try to read the MP4 " +
              "as text. Powered by MiniMax-H3-Video.",
          };
        },
      });

      editor.add({
        name: "generate_3d",
        description:
          "Turn a photo or picture of an object into a textured 3D model " +
          "(GLB) with Microsoft TRELLIS.2-4B, generated on the Local AI host " +
          "over the tailnet. Takes roughly 3-10 minutes (more at higher " +
          "resolution or if the queue is busy) and returns the path of the " +
          "saved .glb. Works best on a single object on a plain background. " +
          "Takes the image by file path (e.g. a ComfyUI kit result saved with " +
          "comfy_download); " +
          "you do not need to look at or read the image, so it works even when " +
          "the current model has no vision.",
        input: {
          type: "object",
          properties: {
            image: {
              type: "string",
              description:
                "Absolute path to the input image file (PNG, JPEG or WebP); just pass " +
                "the path, never read or attach the image first. " +
                "Relative paths resolve from the home directory; ~ is expanded.",
            },
            pipeline_type: {
              type: "string",
              enum: ["512", "1024", "1024_cascade"],
              description:
                "Resolution. 512 (default) is fastest; 1024 and 1024_cascade " +
                "give denser geometry and take roughly 8+ minutes.",
            },
            texture_size: {
              type: "integer",
              enum: [512, 1024, 2048],
              description: "PBR texture resolution. Default 1024.",
            },
            texture: {
              type: "boolean",
              description: "Bake textures (default true). False exports geometry only.",
            },
            steps: {
              type: "integer",
              description: "Optional sampler steps, 4-50 (default ~12; 8 is faster).",
            },
            seed: {
              type: "integer",
              description: "Optional seed for reproducible output (default 42).",
            },
            output_path: {
              type: "string",
              description:
                "Optional path to store the GLB. Absolute, or relative to the " +
                "home directory; ~ is expanded. A directory (or a path without " +
                ".glb) gets a generated file name inside it. " +
                "Default: ~/.local_ai/trellis-silicon/out/.",
            },
          },
          required: ["image"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return {
              content:
                "3D generation is not configured: this plugin still holds the " +
                "__LOCAL_AI_BASE__/__LOCAL_AI_KEY__ placeholders. Run the Local AI client " +
                "installer, or edit ~/.config/opencode/plugins/local-ai-image-generation/index.js " +
                "and replace them with your host URL and mtr_ key.",
            };
          }

          const imgPath = path.resolve(
            os.homedir(),
            String(input.image || "").trim().replace(/^~/, os.homedir()),
          );
          if (!input.image || !existsSync(imgPath)) {
            return { content: `Input image not found: ${imgPath}` };
          }
          const body = {};
          try {
            body.image_base64 = (await inlineImage(imgPath)).data_base64;
          } catch (e) {
            return { content: String(e.message || e) };
          }
          if (["512", "1024", "1024_cascade"].includes(input.pipeline_type))
            body.pipeline_type = input.pipeline_type;
          if ([512, 1024, 2048].includes(input.texture_size))
            body.texture_size = input.texture_size;
          if (typeof input.texture === "boolean") body.texture = input.texture;
          if (Number.isInteger(input.steps)) body.steps = input.steps;
          if (Number.isInteger(input.seed)) body.seed = input.seed;

          let job;
          try {
            const res = await request(`${T3D_API}/v1/jobs`, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${KEY}`,
                "Content-Type": "application/json",
              },
              body: JSON.stringify(body),
              signal: context.signal,
            });
            job = await res.json();
          } catch (e) {
            return {
              content:
                `Could not submit the 3D job to the Local AI host (${T3D_API}): ` +
                `${String(e).slice(0, 300)}. Check Tailscale is up and the host's ` +
                "3D service is running and set up.",
            };
          }

          let status = job;
          const deadline = Date.now() + T3D_TIMEOUT_MS;
          while (status.status === "queued" || status.status === "running") {
            if (Date.now() > deadline) {
              return {
                content:
                  `Job ${job.job_id} is still ${status.status} after ` +
                  `${T3D_TIMEOUT_MS / 60000} minutes; check back with ` +
                  `GET ${T3D_API}/v1/jobs/${job.job_id}.`,
              };
            }
            const pos =
              typeof status.position === "number" ? status.position : null;
            await context.progress({
              status:
                status.status === "running"
                  ? "TRELLIS.2 is building your 3D model…"
                  : `Waiting for TRELLIS.2 (${pos === 0 ? "next in" : pos} in front of the queue)…`,
            });
            await sleep(T3D_POLL_MS);
            try {
              status = await pollStatus(T3D_API, job.job_id, context, deadline);
            } catch (e) {
              return { content: lostTouch(T3D_API, job.job_id, e) };
            }
          }

          if (status.status !== "done") {
            return {
              content: `3D job ${job.job_id} ${status.status}: ${status.error || "no further detail"}.`,
            };
          }

          const outPath = resolveOutput(
            typeof input.output_path === "string" ? input.output_path.trim() : "",
            T3D_OUT_DIR,
            "trellis",
            "glb",
          );
          await mkdir(path.dirname(outPath), { recursive: true });
          await writeFile(outPath, await fetchResult(`${T3D_API}/v1/jobs/${job.job_id}/model`, context.signal));

          return {
            content:
              `3D model saved to ${outPath} (${status.pipeline_type || "512"} ` +
              `pipeline, ${status.texture_size || 1024}px textures` +
              `${Number.isInteger(status.seed) ? `, seed ${status.seed}` : ""}). ` +
              "Tell the user where the file is; open it in any GLB viewer " +
              "(Blender, macOS Quick Look, https://gltf-viewer.donmccurdy.com). " +
              "Powered by Microsoft TRELLIS.2-4B.",
          };
        },
      });

      editor.add({
        name: "comfy_download",
        description:
          "Save the result files of a ComfyUI kit job (the `comfyui` tools) onto " +
          "THIS machine. Those tools only return handles like job:<id>/<file> " +
          "because the images are generated and kept sealed on the host; call " +
          "this with the job_id (all files of the job) or one handle to download " +
          "them with your key and get the local paths. Do this as soon as a " +
          "job is done: the host deletes results about an hour after you " +
          "download them (48 hours at the latest).",
        input: {
          type: "object",
          properties: {
            job_id: {
              type: "string",
              description: "Job id from run_workflow / get_job_status; downloads every output file.",
            },
            handle: {
              type: "string",
              description: "One file, as job:<id>/<file> (instead of job_id).",
            },
            output_dir: {
              type: "string",
              description:
                "Folder to save into (absolute, or relative to the home directory; ~ is " +
                "expanded). Default ~/.local_ai/comfy-out/.",
            },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The Local AI client is not installed: re-run the installer." };
          }
          const want = typeof input.output_dir === "string" ? input.output_dir.trim() : "";
          const dir = want
            ? path.resolve(os.homedir(), want.replace(/^~/, os.homedir()))
            : COMFY_OUT_DIR;
          let files = [];
          try {
            if (typeof input.handle === "string" && input.handle) {
              const m = COMFY_HANDLE.exec(input.handle.trim());
              if (!m || m[1] !== "job") throw new Error("handle must look like job:<id>/<file>");
              files = [{ job: m[2], name: m[3] }];
            } else if (typeof input.job_id === "string" && input.job_id) {
              const id = input.job_id.trim().replace(/[^A-Za-z0-9-]/g, "");
              const res = await comfyFetch(`${COMFY_API}/v1/jobs/${id}`, { signal: context.signal });
              const info = await res.json();
              if (info.status !== "done" && !(info.files || []).length) {
                return {
                  content: `Job ${id} is ${info.status || "not finished"}; it has no files yet. Wait for it with wait_for_job, then call this again.`,
                };
              }
              files = (info.files || []).map((f) => ({ job: id, name: f.name }));
            } else {
              return { content: "Give a job_id or a handle." };
            }
            if (!files.length) return { content: "That job produced no files." };
            await mkdir(dir, { recursive: true });
            const saved = [];
            for (const f of files) {
              const res = await comfyFetch(
                `${COMFY_API}/v1/jobs/${f.job}/files/${encodeURIComponent(f.name)}`,
                { signal: context.signal },
              );
              let dest = path.join(dir, safeName(f.name));
              if (existsSync(dest)) {
                const ext = path.extname(dest);
                dest = path.join(dir, `${path.basename(dest, ext)}-${f.job}${ext}`);
              }
              await writeFile(dest, Buffer.from(await res.arrayBuffer()));
              saved.push(dest);
            }
            return {
              content:
                `Saved ${saved.length} file${saved.length === 1 ? "" : "s"}:\n` +
                saved.join("\n") +
                "\nTell the user where they are. They are decrypted copies on this machine; " +
                "the host keeps the sealed originals for about an hour.",
            };
          } catch (e) {
            return { content: `Download failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "comfy_upload",
        description:
          "Send a local image to the host so the ComfyUI kit tools can use it as an " +
          "input (editing, inspiration, masks, upscaling). The kit cannot read files on " +
          "this machine; this uploads the image sealed to your key and returns a handle " +
          "like upload:<id>/<file>. Pass that handle as image_path (or in a list of " +
          "images) to run_workflow / run_preset / postprocess_saved_output, or to " +
          "review_image to have a host vision model look at a local picture. Result " +
          "handles from earlier jobs (job:<id>/<file>) work the same way, no upload needed.",
        input: {
          type: "object",
          properties: {
            path: {
              type: "string",
              description: "Local image file (PNG, JPEG, WebP, AVIF; up to 50 MB). ~ is expanded.",
            },
          },
          required: ["path"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The Local AI client is not installed: re-run the installer." };
          }
          try {
            const file = path.resolve(
              os.homedir(),
              String(input.path || "").trim().replace(/^~/, os.homedir()),
            );
            const data = await readFile(file);
            if (data.length > 50 * 1024 * 1024) throw new Error("larger than 50 MB");
            const res = await comfyFetch(
              `${COMFY_API}/v1/uploads?name=${encodeURIComponent(safeName(file))}`,
              {
                method: "POST",
                headers: { "Content-Type": "application/octet-stream" },
                body: data,
                signal: context.signal,
              },
            );
            const out = await res.json();
            return {
              content:
                `Uploaded ${path.basename(file)} (${out.bytes} bytes), sealed to your key. ` +
                `Handle: ${out.handle}\nUse it as image_path in the comfyui tools. ` +
                "The host deletes uploads after 24 hours.",
            };
          } catch (e) {
            return { content: `Upload failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "studio_upload",
        description:
          "Send a local file to the host so the `studio` tools can use it: audio or video to " +
          "transcribe (transcribe, look_at_video, smooth_video), an image or PDF to read " +
          "(read_text), or a voice recording to copy (speak's reference_audio). Studio cannot " +
          "read files on this machine; this uploads the file sealed to your key and returns a " +
          "handle like upload:<id>/<file> to pass as that argument. Results of earlier studio " +
          "jobs (job:<id>/<file>) work the same way, no upload needed.",
        input: {
          type: "object",
          properties: {
            path: {
              type: "string",
              description: "Local file (audio, video, image or PDF; up to 200 MB). ~ is expanded.",
            },
          },
          required: ["path"],
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The Local AI client is not installed: re-run the installer." };
          }
          try {
            const file = path.resolve(
              os.homedir(),
              String(input.path || "").trim().replace(/^~/, os.homedir()),
            );
            const data = await readFile(file);
            if (data.length > 200 * 1024 * 1024) throw new Error("larger than 200 MB");
            const res = await comfyFetch(
              `${STUDIO_API}/v1/uploads?name=${encodeURIComponent(safeName(file))}`,
              {
                method: "POST",
                headers: { "Content-Type": "application/octet-stream" },
                body: data,
                signal: context.signal,
              },
            );
            const out = await res.json();
            return {
              content:
                `Uploaded ${path.basename(file)} (${out.bytes} bytes), sealed to your key. ` +
                `Handle: ${out.handle}\nPass it to the studio tool as the file argument. ` +
                "The host deletes uploads after 24 hours.",
            };
          } catch (e) {
            return { content: `Upload failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });

      editor.add({
        name: "studio_download",
        description:
          "Save the result files of a studio job (speech, sound, music, transcripts, read " +
          "text, smoothed video) onto THIS machine. The studio tools return links and handles " +
          "like job:<id>/<file> because results are kept sealed on the host; call this with " +
          "the job id (all its files) or one handle to download them with your key and get " +
          "the local paths. Do it soon after the job is done: the host deletes results about " +
          "an hour after you download them (48 hours at the latest).",
        input: {
          type: "object",
          properties: {
            job_id: { type: "string", description: "Job id (st_…) from a studio tool or get_job; every file." },
            handle: { type: "string", description: "One file, as job:<id>/<file> (instead of job_id)." },
            output_dir: {
              type: "string",
              description:
                "Folder to save into (absolute, or relative to the home directory; ~ is " +
                "expanded). Default ~/.local_ai/studio-out/.",
            },
          },
          additionalProperties: false,
        },
        options: { codemode: false },
        execute: async (input, context) => {
          if (!installed) {
            return { content: "The Local AI client is not installed: re-run the installer." };
          }
          const want = typeof input.output_dir === "string" ? input.output_dir.trim() : "";
          const dir = want
            ? path.resolve(os.homedir(), want.replace(/^~/, os.homedir()))
            : STUDIO_OUT_DIR;
          let files = [];
          try {
            if (typeof input.handle === "string" && input.handle) {
              const m = STUDIO_HANDLE.exec(input.handle.trim());
              if (!m) throw new Error("handle must look like job:<id>/<file>");
              files = [{ job: `st_${m[1]}`, name: m[2] }];
            } else if (typeof input.job_id === "string" && input.job_id) {
              const hex = input.job_id.trim().replace(/^st_/, "").replace(/[^a-f0-9]/g, "");
              const id = `st_${hex}`;
              const res = await comfyFetch(`${STUDIO_API}/v1/jobs/${id}`, { signal: context.signal });
              const info = await res.json();
              if (info.status !== "done") {
                return {
                  content: `Job ${id} is ${info.status || "not finished"}${info.error ? `: ${info.error}` : ""}; ` +
                    "it has no files yet. Wait for it with get_job, then call this again.",
                };
              }
              files = (info.files || []).map((f) => ({ job: id, name: f.name }));
            } else {
              return { content: "Give a job_id or a handle." };
            }
            if (!files.length) return { content: "That job has no files (its answer is in the tool result)." };
            await mkdir(dir, { recursive: true });
            const saved = [];
            for (const f of files) {
              const res = await comfyFetch(
                `${STUDIO_API}/v1/jobs/${f.job}/files/${encodeURIComponent(f.name)}`,
                { signal: context.signal },
              );
              let dest = path.join(dir, safeName(f.name));
              if (existsSync(dest)) {
                const ext = path.extname(dest);
                dest = path.join(dir, `${path.basename(dest, ext)}-${f.job}${ext}`);
              }
              await writeFile(dest, Buffer.from(await res.arrayBuffer()));
              saved.push(dest);
            }
            return {
              content:
                `Saved ${saved.length} file${saved.length === 1 ? "" : "s"}:\n` +
                saved.join("\n") +
                "\nTell the user where they are. They are decrypted copies on this machine; " +
                "the host keeps the sealed originals for about an hour.",
            };
          } catch (e) {
            return { content: `Download failed: ${String(e.message || e).slice(0, 300)}` };
          }
        },
      });
    });
  },
});
