# Rock Outcrop Segmentation Tool

MATLAB GUI for **unsupervised geological segmentation** of tunnel-face
photographs.  Splits a rock outcrop image into geologically meaningful
units using SLIC superpixels + colour/texture features + k-means, then
lets a geologist label and describe each unit and — if an alignment
from [`photo2pc-alignment`](https://github.com/ahmadmehri/photo2pc-alignment)
is loaded — projects the segmented regions back onto the 3-D point
cloud as colour-coded "geo-patches".

![Main GUI](screenshot_1.jpg)
*Main GUI: 10-stage pipeline with a vertical unit legend on the right
of the image preview.  Each row has a clickable colour button (rename
the unit) and a multi-line description box for the geologist.*

![3-D overlay viewer](screenshot_2.jpg)
*3-D viewer: side-by-side photo-coloured cloud (left) and the geologic
overlay (right).  Click a unit chip to highlight just that unit on the
3-D surface; the white connector line points out of the tunnel face to
a colour-coded label.*

---

## Features

- **Single-file tool** ([`RockSegmentationTool.m`](RockSegmentationTool.m))
  with a tabbed dark-theme UI built on `uifigure`.
- **Two input modes**:
  - **Image only** — segments any RGB image (PNG / JPG / BMP / TIFF).
  - **Alignment mode** — load a `<stem>_p2pc_alignment.mat` from the
    [photo2pc-alignment](https://github.com/ahmadmehri/photo2pc-alignment)
    pipeline; segmentation runs on the cropped tunnel-face image, the
    face mask is honoured as transparency, and *3-D geo-patches* are
    produced from the included pixel↔point map.
- **Transparency-aware throughout** — PNG alpha and tunnel-face masks
  are respected at every stage (superpixels, features, k-means,
  smoothing, render, save).
- **Five-stage segmentation pipeline**:
  1. Gaussian smoothing (sigma slider; auto-scaled to the work-res)
  2. SLIC superpixels (count slider; transparency-aware crop)
  3. Per-superpixel features — 5 colour features + 8 Gabor texture
     features (vectorised with `accumarray`, 50-100× faster than the
     naïve per-superpixel loop)
  4. k-means clustering (auto-k via silhouette / CH / gap statistic, or
     manual)
  5. Masked median smoothing + brightness-sorted recolouring
- **Auto-run on Load** — segmentation fires automatically after a
  successful file load.  Re-run button only needed for parameter tweaks.
- **Work-resolution cap** — large crops are auto-downsampled to a
  configurable longest-side (default 2400 px), then the label map is
  upsampled back to full resolution with a small post-pass median to
  clean stair-step boundaries.  Sigma / median kernel / Gabor
  wavelengths are all auto-scaled so slider values keep their
  full-resolution meaning.
- **Per-unit metadata** — vertical legend with one row per detected
  unit.  Click the colour button to rename it; type into the text area
  to attach a free-form geological description (lithology, colour,
  grain size, texture, contacts, weathering, ...).
- **3-D overlay viewer** (alignment mode only):
  - Side-by-side photo / geology views with linked cameras
  - Click a unit chip to isolate that unit (others dim to 20 %)
  - Connector lines pointing out of the tunnel face to labels
  - Opacity slider, Reset view, Close
- **Tooltips on every control** — hover for a 1-2 sentence explanation
  of what each slider, button and checkbox does.

---

## Requirements

- **MATLAB R2022b** or newer (uses `uifigure`/`uitextarea` and
  `accumarray`; older releases will mostly work).
- **Toolboxes:**
  - Image Processing Toolbox (`superpixels`, `adapthisteq`,
    `imgaussfilt`, `imdilate`, `bwdist`, `medfilt2`, `bwconvhull`)
  - Statistics and Machine Learning Toolbox (`kmeans`, `evalclusters`)
  - Computer Vision Toolbox (only for **alignment mode** — `pointCloud`,
    `pcshow`, `pcwrite`)

The auto-k estimator (silhouette / CH / gap) needs the Stats toolbox;
without it the tool falls back to whatever value the spinner shows.
Gabor features use `imfilter` from IPT and are optional via a
checkbox.

---

## Quick start

```matlab
RockSegmentationTool                                  % open the GUI
```

Then:

1. **Load Image** → pick `Test.png` (or any tunnel-face photo).
   Segmentation auto-runs.
2. Adjust **Sigma / Superpixels / Number of Units** sliders if needed
   and click **Re-run**.
3. **Click the colour button** of each unit to rename it; type into the
   text area to describe it.
4. **Save Results** → pick an output folder.

To get 3-D output, first run
[`photo2pc-alignment`](https://github.com/ahmadmehri/photo2pc-alignment)
on the same photo + point cloud to produce a `*_p2pc_alignment.mat`,
then load that .mat here instead of the bare image.

---

## Output files

Clicking **Save Results** writes everything to a folder you pick:

| File | Contents | Always |
|---|---|---|
| `segmentation_overlay.png` | Photo + unit-colour overlay with boundaries; alpha preserved. | yes |
| `unit_<k>.png` | Just unit *k*'s pixels (transparent elsewhere). | yes |
| `unit_metadata.csv` | One row per unit: `unit,name,r,g,b,description`.  Descriptions are flattened to single-line with `" | "` separators. | yes |
| `unit_<k>_3d.ply` | Per-unit 3-D point-cloud patch coloured with the unit's RGB. | alignment mode |
| `geology_overlay_cloud.ply` | Full photo-recoloured cloud with each unit's points repainted to its unit colour. | alignment mode |

Drop the `.ply` files into CloudCompare / MeshLab on top of the
original cloud to inspect the segmentation in full 3-D, or use the
built-in **🌐 View 3D** button for an in-app preview.

---

## Pipeline

| Stage | What happens |
|---|---|
| Load | Reads PNG/JPG/BMP/TIFF (with optional alpha) or a p2pc_alignment.mat (uses `croppedImage` + `croppedFaceMask`). |
| Downsample | Resize to `workRes` longest-side cap (default 2400 px) if larger. Sigma, median kernel and Gabor wavelengths are auto-scaled. |
| Smooth | Gaussian blur. |
| SLIC | Superpixels with transparency-aware bounding-box crop and interior fill. |
| Features | 5 colour features (Hue cos/sin, Saturation, Lightness, Lightness-std) + 8 Gabor responses, all via vectorised `accumarray`. |
| k-means | Either auto-k (silhouette / CH / gap vote) or the spinner value. |
| Median smooth | Masked median filter on the label map, kernel size proportional to work-res. |
| Sort + colour | Clusters re-indexed by mean brightness; colours assigned from a 10-colour palette. |
| Upsample | Label map nearest-neighbour upsampled to full resolution, then a short median pass to clean stair-step boundaries. |
| Render | Overlay drawn on the original photo + boundary lines.  Legend rows populated. |
| Save (optional) | PNGs + CSV + (alignment mode) PLY patches. |
| View 3D (optional, alignment mode) | Side-by-side pcshow of photo cloud vs geo-overlay cloud. |

---

## Tips

- **Auto Optimize** estimates sigma, superpixel count and k from the
  full-resolution image.  Turn it off to dial in those three by hand.
- **Work Resolution** controls the speed / detail trade-off.  Lower it
  (e.g. 1500 px) for faster iteration, raise it (3000-4000 px) when
  fine grain texture matters.  Sigma / median / Gabor wavelengths
  auto-scale so slider values mean the same thing.
- **Gabor Texture Features** matter most when two units have similar
  colour but visibly different grain or fabric.  Cost is small thanks
  to the accumarray-vectorised feature extraction.
- **3-D viewer** uses the *current* camera position of the photo axis
  to decide which way to point label connectors — they always come out
  of the tunnel face toward your viewpoint, no matter how the cloud is
  oriented in world coordinates.

---

## Notes

- `Test.png` is a sample tunnel-face photo for **image-only** mode.
- `Test.mat` (~72 MB) is a sample alignment from
  [photo2pc-alignment](https://github.com/ahmadmehri/photo2pc-alignment)
  for **alignment mode** — load it directly to try the full 3-D
  geo-patch output without running photo2pc first.
- This tool is the **third stage** of a three-stage workflow:
  1. Capture the rock face (photo + LiDAR/photogrammetry point cloud)
  2. Register the photo to the cloud with
     [photo2pc-alignment](https://github.com/ahmadmehri/photo2pc-alignment)
  3. Segment the cropped face into geological units with this tool
