"use strict";

const elements = {
  text: document.querySelector("#share-text"),
  clear: document.querySelector("#clear-button"),
  parse: document.querySelector("#parse-button"),
  parseLabel: document.querySelector("#parse-button .button-label"),
  error: document.querySelector("#error-box"),
  result: document.querySelector("#result-section"),
  tabImages: document.querySelector("#tab-images"),
  tabVideo: document.querySelector("#tab-video"),
  platform: document.querySelector("#platform-badge"),
  type: document.querySelector("#content-type"),
  imageEmpty: document.querySelector("#image-empty"),
  imageContent: document.querySelector("#image-content"),
  imageStage: document.querySelector("#image-stage"),
  image: document.querySelector("#result-image"),
  imageLoading: document.querySelector("#image-loading"),
  imageError: document.querySelector("#image-error"),
  imageErrorMessage: document.querySelector("#image-error-message"),
  imageCounter: document.querySelector("#image-counter"),
  thumbnailStrip: document.querySelector("#thumbnail-strip"),
  retryImage: document.querySelector("#retry-image"),
  copyImage: document.querySelector("#copy-image"),
  saveImage: document.querySelector("#save-image"),
  saveAll: document.querySelector("#save-all"),
  photoSaveActions: document.querySelector("#photo-save-actions"),
  saveImageToPhotos: document.querySelector("#save-image-to-photos"),
  saveAllToPhotos: document.querySelector("#save-all-to-photos"),
  photoSaveTestMode: document.querySelector("#photo-save-test-mode"),
  photoSaveStatus: document.querySelector("#photo-save-status"),
  installShortcut: document.querySelector("#install-shortcut-link"),
  saveLivePhoto: document.querySelector("#save-live-photo"),
  videoEmpty: document.querySelector("#video-empty"),
  videoContent: document.querySelector("#video-content"),
  videoCounter: document.querySelector("#video-counter"),
  videoPicker: document.querySelector("#video-picker"),
  video: document.querySelector("#result-video"),
  videoStatus: document.querySelector("#video-status"),
  videoFormat: document.querySelector("#video-format"),
  videoSource: document.querySelector("#video-source"),
  downloadVideo: document.querySelector("#download-video"),
  title: document.querySelector("#title-text"),
  copyTitle: document.querySelector("#copy-title"),
  toast: document.querySelector("#toast"),
};

const state = {
  data: null,
  imageIndex: 0,
  touchStartX: 0,
  touchStartY: 0,
  busyActions: new Set(),
  toastTimer: 0,
  imageRequestId: 0,
  imageLoadStartedAt: 0,
  prefetchedImage: null,
  imageRetryCount: 0,
  lastImageErrorCode: "",
  selectedVideoFormat: null,
  videoIndex: 0,
  photoSave: null,
  photoSaveStatus: null,
  photoPollTimer: 0,
  photoPollGeneration: 0,
};

const urlPattern = /https?:\/\/[^\s<>"'\u3000]+/i;

elements.clear.addEventListener("click", clearAll);
elements.parse.addEventListener("click", parseShare);
elements.retryImage.addEventListener("click", () => withBusy("retry-image", elements.retryImage, retryCurrentImage));
elements.copyImage.addEventListener("click", () => withBusy("copy-image", elements.copyImage, copyCurrentImage));
elements.saveImage.addEventListener("click", () => withBusy("save-image", elements.saveImage, downloadCurrentImage));
elements.saveAll.addEventListener("click", () => withBusy("save-all", elements.saveAll, downloadAllImages));
elements.saveLivePhoto.addEventListener("click", () => withBusy("save-live-photo", elements.saveLivePhoto, downloadCurrentLivePhoto));
elements.downloadVideo.addEventListener("click", () => withBusy("download-video", elements.downloadVideo, downloadVideo));
elements.copyTitle.addEventListener("click", () => withBusy("copy-title", elements.copyTitle, copyTitle));
elements.videoFormat.addEventListener("change", selectVideoFormat);
[elements.saveImageToPhotos, elements.saveAllToPhotos].forEach((link) => {
  link.addEventListener("click", (event) => {
    if (!link.getAttribute("href")) event.preventDefault();
  });
});

document.querySelectorAll("[data-tab]").forEach((button) => {
  button.addEventListener("click", () => selectTab(button.dataset.tab));
});

elements.image.addEventListener("load", () => {
  elements.imageLoading.hidden = true;
  elements.imageError.hidden = true;
  elements.image.hidden = false;
  logImagePerformance();
  prefetchNextImage();
});

elements.image.addEventListener("error", () => {
  showImageFailure("MEDIA_DECODE_FAILED", "图片二进制解码失败，请重新解析后再试");
});

elements.imageStage.addEventListener("touchstart", (event) => {
  const touch = event.changedTouches[0];
  state.touchStartX = touch.clientX;
  state.touchStartY = touch.clientY;
}, { passive: true });

elements.imageStage.addEventListener("touchend", (event) => {
  const touch = event.changedTouches[0];
  const deltaX = touch.clientX - state.touchStartX;
  const deltaY = touch.clientY - state.touchStartY;
  if (Math.abs(deltaX) > 50 && Math.abs(deltaX) > Math.abs(deltaY) * 1.25) {
    showRelativeImage(deltaX < 0 ? 1 : -1);
  }
}, { passive: true });

elements.imageStage.addEventListener("click", (event) => {
  if (event.target.closest("button")) return;
  const rect = elements.imageStage.getBoundingClientRect();
  const position = (event.clientX - rect.left) / rect.width;
  if (position < 0.4) showRelativeImage(-1);
  if (position > 0.6) showRelativeImage(1);
});

elements.imageStage.addEventListener("keydown", (event) => {
  if (event.key === "ArrowLeft") showRelativeImage(-1);
  if (event.key === "ArrowRight") showRelativeImage(1);
});

async function parseShare() {
  hideError();
  const text = elements.text.value.trim();
  if (!text) {
    showError("请先粘贴分享内容。");
    elements.text.focus();
    return;
  }
  if (!urlPattern.test(text)) {
    showError("分享内容中没有找到 http 或 https 链接。");
    return;
  }
  resetParsedResult();
  setParseLoading(true);
  try {
    const response = await fetch("/api/parse", {
      method: "POST",
      headers: { "Content-Type": "application/json", "Accept": "application/json" },
      body: JSON.stringify({ text }),
      cache: "no-store",
    });
    const payload = await response.json().catch(() => null);
    if (!response.ok || !payload?.success) {
      const traceSuffix = payload?.trace_id ? `（追踪号：${payload.trace_id}）` : "";
      throw new Error(`${payload?.error || `解析失败（HTTP ${response.status}）`}${traceSuffix}`);
    }
    renderResult(payload);
  } catch (error) {
    showError(error instanceof Error ? error.message : "网络请求失败，请稍后重试。");
  } finally {
    setParseLoading(false);
  }
}

function renderResult(data) {
  state.data = data;
  state.imageIndex = 0;
  const platformLabels = { douyin: "抖音", xiaohongshu: "小红书", twitter: "X / Twitter" };
  elements.platform.textContent = platformLabels[data.platform] || data.platform || "未知平台";
  const labels = { image: "图片内容", video: "视频内容", mixed: "图片和视频" };
  elements.type.textContent = labels[data.content_type] || "解析完成";
  elements.title.textContent = data.title || "未解析到标题";
  const hasImages = Array.isArray(data.images) && data.images.length > 0;
  const isVideoResult = data.content_type === "video";
  elements.imageEmpty.hidden = hasImages;
  elements.imageContent.hidden = !hasImages;
  elements.saveAll.disabled = !hasImages;
  configurePhotoSave(data.photo_save, hasImages);
  if (hasImages) loadCurrentImage();

  const videos = Array.isArray(data.videos) && data.videos.length
    ? data.videos
    : (data.video?.proxy_url ? [data.video] : []);
  const hasVideo = videos.length > 0;
  elements.videoEmpty.hidden = hasVideo;
  elements.videoContent.hidden = !hasVideo;
  state.videoIndex = 0;
  state.selectedVideoFormat = null;
  if (hasVideo) {
    renderVideoPicker();
    renderCurrentVideo();
  } else {
    clearVideoPlayer();
  }
  elements.tabImages.hidden = isVideoResult;
  elements.tabVideo.hidden = !hasVideo && !isVideoResult;
  elements.result.hidden = false;
  selectTab(isVideoResult ? "video" : "images");
  elements.result.scrollIntoView({ behavior: "smooth", block: "start" });
}

function currentVideos() {
  if (Array.isArray(state.data?.videos) && state.data.videos.length) return state.data.videos;
  return state.data?.video?.proxy_url ? [state.data.video] : [];
}

function currentVideo() {
  return currentVideos()[state.videoIndex] || null;
}

function clearVideoPlayer() {
  elements.video.pause();
  elements.video.removeAttribute("src");
  elements.video.removeAttribute("poster");
  elements.video.load();
  elements.videoStatus.textContent = "";
  elements.videoSource.textContent = "";
  elements.videoFormat.replaceChildren();
  elements.videoPicker.replaceChildren();
}

function renderVideoPicker() {
  const videos = currentVideos();
  elements.videoPicker.replaceChildren();
  elements.videoPicker.hidden = videos.length < 2;
  videos.forEach((video, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `video-picker-button${index === state.videoIndex ? " is-active" : ""}`;
    button.setAttribute("aria-label", `查看视频 ${index + 1}`);
    if (video.poster_proxy_url) {
      const thumbnail = document.createElement("img");
      thumbnail.src = video.poster_proxy_url;
      thumbnail.alt = "";
      thumbnail.loading = "lazy";
      button.append(thumbnail);
    } else {
      button.textContent = `视频 ${index + 1}`;
    }
    button.addEventListener("click", () => selectVideo(index));
    elements.videoPicker.append(button);
  });
}

function selectVideo(index) {
  if (!currentVideos()[index] || index === state.videoIndex) return;
  state.videoIndex = index;
  state.selectedVideoFormat = null;
  renderVideoPicker();
  renderCurrentVideo();
}

function renderCurrentVideo() {
  const video = currentVideo();
  if (!video) return;
  elements.video.pause();
  elements.video.src = video.proxy_url;
  if (video.poster_proxy_url) elements.video.poster = video.poster_proxy_url;
  else elements.video.removeAttribute("poster");
  elements.video.load();
  const videos = currentVideos();
  elements.videoCounter.textContent = `视频 ${state.videoIndex + 1}/${videos.length}`;
  const watermarkLabels = {
    clean_hint: "优先线路；实际画面水印状态仍需人工确认",
    unknown: state.data?.platform === "twitter" ? "X/Twitter 公开媒体，可直接播放或下载" : "可下载，水印状态未知",
    watermarked_hint: "可能含平台水印；已作为可用回退线路",
  };
  elements.videoStatus.textContent = video.animated_gif
    ? "这是循环视频（animated_gif），将按 MP4 播放和下载"
    : (watermarkLabels[video.watermark_state] || "可下载，水印状态未知");
  const formats = Array.isArray(video.formats) ? video.formats : [];
  elements.videoFormat.replaceChildren();
  formats.forEach((videoFormat) => {
    const option = document.createElement("option");
    option.value = videoFormat.format_id;
    option.textContent = `${videoFormat.label} · ${videoFormat.mirror_count} 个镜像`;
    elements.videoFormat.append(option);
  });
  elements.videoFormat.hidden = formats.length < 2;
  state.selectedVideoFormat = formats[0] || null;
  const sourceLabels = {
    structured_bit_rate: "结构化多码率播放源",
    structured_root_h264: "结构化 H.264 播放源",
    structured_root_play: "结构化根级播放源",
    structured_web_bitrate: "结构化 Web 多码率播放源",
    structured_download: "结构化回退源",
    twitter_provider_mp4: "X/Twitter 直连 MP4",
    twitter_provider_mp4_tagless: "X/Twitter 直连 MP4 备用地址",
    twitter_provider_hls: "X/Twitter HLS 回退源",
  };
  const protocol = state.selectedVideoFormat?.protocol?.toUpperCase();
  elements.videoSource.textContent = `当前来源：${sourceLabels[video.source_strategy] || "结构化播放源"}${protocol ? `；协议：${protocol}` : ""}`;
}

async function loadCurrentImage({ isRetry = false } = {}) {
  const images = state.data?.images || [];
  if (!images.length) return;
  const image = images[state.imageIndex];
  if (!isRetry) {
    state.imageRetryCount = 0;
    state.lastImageErrorCode = "";
  }
  ++state.imageRequestId;
  elements.imageLoading.hidden = false;
  elements.imageError.hidden = true;
  elements.image.hidden = true;
  elements.imageCounter.textContent = `${state.imageIndex + 1}/${images.length}`;
  elements.saveImage.textContent = `保存图${state.imageIndex + 1}`;
  updatePhotoSaveLinks();
  elements.saveLivePhoto.hidden = !image.live_photo?.download_url;
  elements.image.alt = `解析到的第 ${state.imageIndex + 1} 张图片，共 ${images.length} 张`;
  elements.image.removeAttribute("src");
  if (image.width && image.height) {
    elements.image.width = image.width;
    elements.image.height = image.height;
  } else {
    elements.image.removeAttribute("width");
    elements.image.removeAttribute("height");
  }
  elements.image.loading = "eager";
  elements.image.fetchPriority = "high";
  state.imageLoadStartedAt = performance.now();
  const previewUrl = image.previewUrl || image.preview_url || image.proxy_url;
  elements.image.src = isRetry ? `${previewUrl}&retry=${Date.now()}` : previewUrl;
  renderNearbyThumbnails();
}

async function retryCurrentImage() {
  if (["MEDIA_TOKEN_EXPIRED", "MEDIA_TOKEN_NOT_FOUND"].includes(state.lastImageErrorCode)) {
    showToast("请重新点击“开始提取”获取新的图片链接", 3600);
    return;
  }
  if (state.imageRetryCount >= 2) {
    showToast("当前图片已连续重试两次，请稍后再试或重新提取", 3600);
    return;
  }
  state.imageRetryCount += 1;
  await loadCurrentImage({ isRetry: true });
}

function showImageFailure(code, serverMessage) {
  const messages = {
    MEDIA_TOKEN_EXPIRED: "图片链接已过期，请重新解析",
    MEDIA_TOKEN_NOT_FOUND: "图片链接不存在，请重新解析",
    MEDIA_DOMAIN_BLOCKED: "图片来源域名暂未支持",
    MEDIA_UPSTREAM_FORBIDDEN: "图片服务器拒绝访问，请重新解析后再试",
    MEDIA_UPSTREAM_NOT_FOUND: "图片服务器未找到该图片，请重新解析",
    MEDIA_UPSTREAM_RATE_LIMITED: "图片服务器请求过于频繁，请稍后重试",
    MEDIA_UPSTREAM_TIMEOUT: "图片服务器响应超时，请稍后重试",
    MEDIA_UPSTREAM_HTML: "平台返回了验证页面，暂时无法加载图片",
    MEDIA_INVALID_CONTENT_TYPE: "图片格式响应异常，暂时无法加载",
    MEDIA_DECODE_FAILED: "图片解码失败，请重新解析后再试",
    MEDIA_JPEG_CONVERSION_FAILED: "图片转为 JPEG 失败，请重新解析后再试",
    MEDIA_ALL_CANDIDATES_FAILED: "这张图片的全部资源候选暂时都无法访问",
    MEDIA_CONNECTION_FAILED: "无法连接图片服务器，请稍后重试",
  };
  const message = messages[code] || serverMessage || "图片加载失败，请稍后重试";
  state.lastImageErrorCode = code;
  elements.imageLoading.hidden = true;
  elements.image.hidden = true;
  elements.imageErrorMessage.textContent = message;
  elements.imageError.hidden = false;
  showToast(message, 3600);
}

function prefetchNextImage() {
  const images = state.data?.images || [];
  if (images.length < 2) return;
  const nextIndex = (state.imageIndex + 1) % images.length;
  const nextUrl = images[nextIndex].previewUrl || images[nextIndex].preview_url || images[nextIndex].proxy_url;
  const prefetch = new Image();
  prefetch.loading = "lazy";
  prefetch.fetchPriority = "low";
  prefetch.decoding = "async";
  prefetch.src = nextUrl;
  state.prefetchedImage = prefetch;
}

function logImagePerformance() {
  const elapsed = Math.round(performance.now() - state.imageLoadStartedAt);
  const entries = performance.getEntriesByName(elements.image.currentSrc || elements.image.src);
  const entry = entries.at(-1);
  console.info("image-preview-performance", {
    index: state.imageIndex + 1,
    elapsedMs: elapsed,
    transferBytes: entry?.transferSize || 0,
    decodedBytes: entry?.decodedBodySize || 0,
    cacheObserved: Boolean(entry && entry.transferSize === 0),
  });
}

function showRelativeImage(offset) {
  const count = state.data?.images?.length || 0;
  if (!count) return;
  state.imageIndex = (state.imageIndex + offset + count) % count;
  loadCurrentImage();
}

function renderNearbyThumbnails() {
  const images = state.data?.images || [];
  elements.thumbnailStrip.replaceChildren();
  if (images.length < 2) return;
  const indexes = [];
  for (let offset = -2; offset <= 2; offset += 1) {
    const index = (state.imageIndex + offset + images.length) % images.length;
    if (!indexes.includes(index)) indexes.push(index);
  }
  indexes.forEach((index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `thumbnail-button${index === state.imageIndex ? " is-active" : ""}`;
    button.setAttribute("aria-label", `查看第 ${index + 1} 张图片`);
    const thumbnail = document.createElement("img");
    thumbnail.alt = "";
    thumbnail.loading = "lazy";
    thumbnail.decoding = "async";
    thumbnail.fetchPriority = "low";
    thumbnail.src = images[index].previewUrl || images[index].preview_url || images[index].proxy_url;
    button.append(thumbnail);
    button.addEventListener("click", () => {
      state.imageIndex = index;
      loadCurrentImage();
    });
    elements.thumbnailStrip.append(button);
  });
}

function selectTab(name) {
  document.querySelectorAll("[data-tab]").forEach((button) => {
    const selected = button.dataset.tab === name;
    button.classList.toggle("is-active", selected);
    button.setAttribute("aria-selected", String(selected));
  });
  document.querySelectorAll(".tab-panel").forEach((panel) => {
    panel.hidden = panel.id !== `panel-${name}`;
  });
}

async function copyCurrentImage() {
  const image = state.data?.images?.[state.imageIndex];
  if (!image) return;
  await copyText(image.url);
  showToast("图片原始链接已复制");
}

async function copyTitle() {
  await copyText(state.data?.title || "");
  showToast("标题文字已复制");
}

function isIOSDevice() {
  return /iPhone|iPad|iPod/i.test(navigator.userAgent)
    || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
}

function configurePhotoSave(photoSave, hasImages) {
  stopPhotoSavePolling();
  const ios = isIOSDevice();
  state.photoSave = photoSave || null;
  state.photoSaveStatus = null;
  elements.saveImage.hidden = ios;
  elements.saveAll.hidden = ios;
  elements.photoSaveActions.hidden = !ios || !hasImages;
  elements.photoSaveTestMode.hidden = !ios || !hasImages || !photoSave?.local_http_test_mode;
  elements.photoSaveStatus.hidden = !ios || !hasImages;
  elements.installShortcut.hidden = !ios || !hasImages;
  if (!ios || !hasImages) return;

  if (!photoSave?.available) {
    setPhotoLink(elements.saveImageToPhotos, "保存单张到相册", "");
    setPhotoLink(elements.saveAllToPhotos, "保存全部到相册", "");
    elements.photoSaveStatus.textContent = photoSave?.reason || "相册保存当前不可用，请先配置可信 HTTPS。";
    return;
  }
  setPhotoLink(elements.saveImageToPhotos, "正在准备相册", "");
  setPhotoLink(elements.saveAllToPhotos, "正在准备相册", "");
  elements.photoSaveStatus.textContent = "迷你主机正在准备全分辨率图片…";
  pollPhotoSaveStatus(++state.photoPollGeneration);
}

async function pollPhotoSaveStatus(generation) {
  if (generation !== state.photoPollGeneration || !state.photoSave?.all_job_status_url) return;
  try {
    const configured = new URL(state.photoSave.all_job_status_url);
    const response = await fetch(`${configured.pathname}${configured.search}`, {
      headers: { "Accept": "application/json" },
      cache: "no-store",
    });
    const payload = await response.json().catch(() => null);
    if (!response.ok || !payload?.success) {
      throw new Error(payload?.error || `相册准备状态读取失败（HTTP ${response.status}）`);
    }
    state.photoSaveStatus = payload;
    updatePhotoSaveLinks();
    if (payload.status === "preparing") {
      elements.photoSaveStatus.textContent = `正在准备相册：${payload.ready_count}/${payload.total_count} 张完成`;
      state.photoPollTimer = window.setTimeout(() => pollPhotoSaveStatus(generation), 1000);
    } else if (payload.status === "ready") {
      elements.photoSaveStatus.textContent = `已准备 ${payload.ready_count}/${payload.total_count} 张；点击后由快捷指令逐张保存。`;
    } else if (payload.status === "ready_partial") {
      elements.photoSaveStatus.textContent = `已准备 ${payload.ready_count}/${payload.total_count} 张，${payload.failed_count} 张失败；只会保存准备成功的图片。`;
    } else {
      elements.photoSaveStatus.textContent = "图片准备全部失败，请重新解析。";
    }
  } catch (error) {
    if (generation !== state.photoPollGeneration) return;
    setPhotoLink(elements.saveImageToPhotos, "保存单张到相册", "");
    setPhotoLink(elements.saveAllToPhotos, "保存全部到相册", "");
    elements.photoSaveStatus.textContent = error instanceof Error ? error.message : "相册准备状态读取失败。";
  }
}

function updatePhotoSaveLinks() {
  if (!isIOSDevice() || !state.photoSave?.available) return;
  const status = state.photoSaveStatus;
  const callback = state.photoSave.callback_url;
  const allReady = status?.status === "ready" || status?.status === "ready_partial";
  setPhotoLink(
    elements.saveAllToPhotos,
    allReady ? `保存全部 ${status.ready_count} 张到相册` : "正在准备相册",
    allReady ? buildShortcutURL(state.photoSave.all_job_text_url, callback) : "",
  );
  const itemStatus = status?.items?.[state.imageIndex]?.status;
  const singleJob = state.photoSave.single_job_text_urls?.[state.imageIndex];
  const singleReady = itemStatus === "ready" && singleJob;
  setPhotoLink(
    elements.saveImageToPhotos,
    singleReady ? `保存图${state.imageIndex + 1}到相册` : (itemStatus === "failed" ? `图${state.imageIndex + 1}准备失败` : "正在准备相册"),
    singleReady ? buildShortcutURL(singleJob, callback) : "",
  );
}

function setPhotoLink(link, label, href) {
  link.textContent = label;
  if (href) {
    link.href = href;
    link.setAttribute("aria-disabled", "false");
    link.classList.remove("is-disabled");
  } else {
    link.removeAttribute("href");
    link.setAttribute("aria-disabled", "true");
    link.classList.add("is-disabled");
  }
}

function buildShortcutURL(jobUrl, callbackBase) {
  const shortcut = new URL("shortcuts://x-callback-url/run-shortcut");
  shortcut.searchParams.set("name", "媒体提取器保存");
  shortcut.searchParams.set("input", "text");
  shortcut.searchParams.set("text", jobUrl);
  [
    ["x-success", "success"],
    ["x-cancel", "cancel"],
    ["x-error", "error"],
  ].forEach(([key, value]) => {
    const callback = new URL(callbackBase);
    callback.searchParams.set("photo_save", value);
    shortcut.searchParams.set(key, callback.toString());
  });
  return shortcut.toString();
}

function stopPhotoSavePolling() {
  window.clearTimeout(state.photoPollTimer);
  state.photoPollTimer = 0;
  state.photoPollGeneration += 1;
}

async function copyText(text) {
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const helper = document.createElement("textarea");
  helper.value = text;
  helper.readOnly = true;
  helper.style.position = "fixed";
  helper.style.opacity = "0";
  document.body.appendChild(helper);
  helper.select();
  helper.setSelectionRange(0, helper.value.length);
  const copied = document.execCommand("copy");
  helper.remove();
  if (!copied) throw new Error("复制失败，请长按文字手动复制。");
}

async function downloadCurrentImage() {
  const index = state.imageIndex;
  await downloadImageAt(index);
  showToast(`已发起第 ${index + 1} 张原图下载`);
}

async function downloadImageAt(index) {
  const image = state.data?.images?.[index];
  if (!image) throw new Error("图片不存在，请重新解析。");
  const response = await fetch(image.downloadUrl || image.download_url || `${image.proxy_url}&download=1`, { cache: "no-store" });
  const contentType = (response.headers.get("Content-Type") || "").split(";", 1)[0].toLowerCase();
  if (!response.ok || !contentType.startsWith("image/") || contentType === "image/svg+xml") {
    const payload = await response.json().catch(() => null);
    throw new Error(payload?.error || `图片下载失败（HTTP ${response.status}）`);
  }
  const blob = await response.blob();
  if (!blob.size) throw new Error("服务器返回了空图片。");
  const extensions = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/gif": "gif", "image/avif": "avif" };
  const filename = `image_${String(index + 1).padStart(3, "0")}.${extensions[contentType] || "img"}`;
  const blobUrl = URL.createObjectURL(blob);
  triggerDownload(blobUrl, filename);
  window.setTimeout(() => URL.revokeObjectURL(blobUrl), 30_000);
}

async function downloadAllImages() {
  const images = state.data?.images || [];
  if (!images.length) throw new Error("当前没有可保存的图片。");
  const taskToken = state.data?.task_token;
  if (!taskToken) throw new Error("批量下载任务已失效，请重新解析。");
  const form = document.createElement("form");
  form.method = "POST";
  form.action = "/api/download-all";
  form.hidden = true;
  const input = document.createElement("input");
  input.type = "hidden";
  input.name = "task_token";
  input.value = taskToken;
  form.append(input);
  document.body.append(form);
  form.submit();
  window.setTimeout(() => form.remove(), 1000);
  showToast("服务器正在打包原图，下载将自动开始", 3200);
}

async function downloadCurrentLivePhoto() {
  const livePhoto = state.data?.images?.[state.imageIndex]?.live_photo;
  if (!livePhoto?.download_url) throw new Error("当前图片没有 Live Photo 视频。");
  triggerDownload(livePhoto.download_url, `live_photo_${String(state.imageIndex + 1).padStart(3, "0")}.mp4`);
  showToast("已开始下载当前 Live Photo 视频");
}

async function downloadVideo() {
  const video = currentVideo();
  if (!video) return;
  const extension = state.selectedVideoFormat?.extension || "mp4";
  const prefix = state.data?.platform === "twitter" ? `twitter_video_${state.videoIndex + 1}` : "video";
  triggerDownload(state.selectedVideoFormat?.download_url || video.download_proxy_url || `${video.proxy_url}&download=1`, `${prefix}.${extension}`);
  showToast("已开始下载视频");
}

function selectVideoFormat() {
  const formats = currentVideo()?.formats || [];
  const selected = formats.find((item) => item.format_id === elements.videoFormat.value);
  if (!selected) return;
  state.selectedVideoFormat = selected;
  if (selected.preview_url) {
    elements.video.src = selected.preview_url;
    elements.video.load();
  }
}

function triggerDownload(url, filename) {
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.rel = "noopener";
  link.hidden = true;
  document.body.appendChild(link);
  link.click();
  link.remove();
}

function sleep(milliseconds) {
  return new Promise((resolve) => window.setTimeout(resolve, milliseconds));
}

async function withBusy(key, button, action) {
  if (state.busyActions.has(key)) return;
  state.busyActions.add(key);
  button.disabled = true;
  try {
    await action();
  } catch (error) {
    showToast(error instanceof Error ? error.message : "操作失败，请重试。", 4200);
  } finally {
    window.setTimeout(() => {
      state.busyActions.delete(key);
      button.disabled = false;
    }, 600);
  }
}

function setParseLoading(loading) {
  elements.parse.disabled = loading;
  elements.clear.disabled = loading;
  elements.parse.classList.toggle("is-loading", loading);
  elements.parse.setAttribute("aria-busy", String(loading));
  elements.parseLabel.textContent = loading ? "解析中…" : "开始提取";
}

function clearAll() {
  elements.text.value = "";
  resetParsedResult();
  hideError();
  elements.text.focus();
}

function resetParsedResult() {
  stopPhotoSavePolling();
  elements.result.hidden = true;
  elements.video.pause();
  elements.video.removeAttribute("src");
  elements.video.removeAttribute("poster");
  elements.video.load();
  elements.image.removeAttribute("src");
  state.prefetchedImage = null;
  state.lastImageErrorCode = "";
  state.imageRetryCount = 0;
  state.data = null;
  state.imageIndex = 0;
  state.selectedVideoFormat = null;
  state.videoIndex = 0;
  state.photoSave = null;
  state.photoSaveStatus = null;
  elements.videoPicker.replaceChildren();
  elements.thumbnailStrip.replaceChildren();
  elements.saveLivePhoto.hidden = true;
  elements.photoSaveActions.hidden = true;
  elements.photoSaveTestMode.hidden = true;
  elements.photoSaveStatus.hidden = true;
  elements.installShortcut.hidden = true;
  elements.saveImage.hidden = false;
  elements.saveAll.hidden = false;
  setPhotoLink(elements.saveImageToPhotos, "正在准备相册", "");
  setPhotoLink(elements.saveAllToPhotos, "正在准备相册", "");
}

function showError(message) {
  elements.error.textContent = message;
  elements.error.hidden = false;
}

function hideError() {
  elements.error.textContent = "";
  elements.error.hidden = true;
}

function showToast(message, duration = 2200) {
  window.clearTimeout(state.toastTimer);
  elements.toast.textContent = message;
  elements.toast.hidden = false;
  state.toastTimer = window.setTimeout(() => {
    elements.toast.hidden = true;
  }, duration);
}

if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/static/sw.js?v=18").then((registration) => {
      registration.addEventListener("updatefound", () => {
        const worker = registration.installing;
        worker?.addEventListener("statechange", () => {
          if (worker.state === "installed" && navigator.serviceWorker.controller) {
            showToast("检测到版本更新，请刷新页面。", 8000);
          }
        });
      });
    }).catch((error) => {
      console.warn("Service worker registration failed:", error);
    });
  });
}
