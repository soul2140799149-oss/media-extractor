from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_save_all_uses_server_zip_without_loading_every_image_in_browser():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    assert 'form.action = "/api/download-all"' in source
    assert "form.submit()" in source
    section = source[source.index("async function downloadAllImages"):source.index("async function downloadCurrentLivePhoto")]
    assert "await downloadImageAt(index)" not in section


def test_service_worker_excludes_api_media_and_mobileconfig():
    source = (ROOT / "static" / "sw.js").read_text(encoding="utf-8")
    assert 'url.pathname.startsWith("/api/")' in source
    assert 'url.pathname.endsWith(".mobileconfig")' in source
    assert 'url.pathname.startsWith("/media/")' in source
    assert 'url.pathname.startsWith("/download/")' in source
    assert 'url.pathname.startsWith("/tasks/")' in source
    assert 'url.pathname === "/ios-photo-callback"' in source
    assert 'url.searchParams.has("token")' in source
    assert "media-extractor-static-v3" in source
    assert "media-extractor-static-v5" in source
    assert "media-extractor-static-v6" in source
    assert "media-extractor-static-v7" in source
    assert "media-extractor-static-v8" in source
    assert "media-extractor-static-v9" in source
    assert "media-extractor-static-v10" in source
    assert "media-extractor-static-v11" in source
    assert "media-extractor-static-v12" in source
    assert "media-extractor-static-v13" in source
    assert "media-extractor-static-v14" in source
    assert "media-extractor-static-v15" in source
    assert "media-extractor-static-v16" in source
    assert "media-extractor-static-v17" in source


def test_image_preview_uses_native_img_loading_and_separate_download_url():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    assert "image.preview_url || image.proxy_url" in source
    assert "image.download_url ||" in source
    assert "response.blob()" not in source[source.index("async function loadCurrentImage"):source.index("async function retryCurrentImage")]
    assert "prefetchNextImage" in source


def test_new_parse_clears_stale_media_and_uses_versioned_static_assets():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    html = (ROOT / "templates" / "index.html").read_text(encoding="utf-8")
    assert "resetParsedResult();\n  setParseLoading(true);" in source
    assert 'register("/static/sw.js?v=18")' in source
    assert "/static/app.js?v=18" in html
    assert "检测到版本更新，请刷新页面。" in source


def test_manifest_lists_every_supported_platform():
    manifest = (ROOT / "static" / "manifest.webmanifest").read_text(encoding="utf-8")
    assert "抖音、小红书和 X/Twitter" in manifest


def test_frontend_submits_xiaohongshu_without_maintaining_a_platform_allowlist():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    parse_section = source[source.index("async function parseShare"):source.index("function renderResult")]
    assert "urlPattern.test(text)" in parse_section
    assert 'fetch("/api/parse"' in parse_section
    assert "xiaohongshu.com" not in parse_section
    assert "xhslink.com" not in parse_section
    assert "rednote.com" not in parse_section


def test_video_result_uses_video_tab_poster_and_dedicated_download_url():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    template = (ROOT / "templates" / "index.html").read_text(encoding="utf-8")
    assert 'data.content_type === "video"' in source
    assert 'selectTab(isVideoResult ? "video" : "images")' in source
    assert "poster_proxy_url" in source
    assert "download_proxy_url" in source
    assert '<video id="result-video" controls playsinline preload="metadata"' in template
    assert 'id="video-format"' in template
    assert "selectedVideoFormat?.download_url" in source
    assert "可下载，水印状态未知" in source


def test_twitter_multi_video_picker_is_touch_friendly_and_backward_compatible():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    template = (ROOT / "templates" / "index.html").read_text(encoding="utf-8")
    assert "X / Twitter" in source
    assert "Array.isArray(data.videos)" in source
    assert "[data.video]" in source
    assert 'id="video-picker"' in template
    assert 'id="video-counter"' in template
    assert "抖音、小红书或 X/Twitter" in template


def test_ios_photo_links_are_prebuilt_without_async_click_work():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    template = (ROOT / "templates" / "index.html").read_text(encoding="utf-8")
    assert 'id="save-image-to-photos"' in template
    assert 'id="save-all-to-photos"' in template
    assert 'new URL("shortcuts://x-callback-url/run-shortcut")' in source
    assert 'shortcut.searchParams.set("name", "媒体提取器保存")' in source
    assert 'shortcut.searchParams.set("text", jobUrl)' in source
    assert "state.photoSave.all_job_text_url" in source
    assert 'state.photoSave.single_job_text_urls?.[state.imageIndex]' in source
    click_section = source[
        source.index("[elements.saveImageToPhotos, elements.saveAllToPhotos]"):
        source.index('document.querySelectorAll("[data-tab]")')
    ]
    assert "await " not in click_section
    assert "fetch(" not in click_section
    assert "setTimeout" not in click_section


def test_photo_save_status_is_polled_before_links_are_enabled():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    assert "async function pollPhotoSaveStatus" in source
    assert 'cache: "no-store"' in source
    assert 'payload.status === "ready_partial"' in source
    assert 'link.removeAttribute("href")' in source
    assert 'link.href = href' in source


def test_local_http_photo_mode_has_a_visible_development_warning():
    source = (ROOT / "static" / "app.js").read_text(encoding="utf-8")
    template = (ROOT / "templates" / "index.html").read_text(encoding="utf-8")
    assert 'id="photo-save-test-mode"' in template
    assert "当前为局域网测试模式，正式部署需要 HTTPS。" in template
    assert "photoSave?.local_http_test_mode" in source


def test_shortcut_install_and_callback_pages_describe_real_ios_limits():
    install = (ROOT / "templates" / "install-shortcut.html").read_text(encoding="utf-8")
    callback = (ROOT / "templates" / "ios-photo-callback.html").read_text(encoding="utf-8")
    assert "获取 URL 内容" in install
    assert "拆分文本" in install
    assert "分隔符选择“新行”" in install
    assert "存储到照片相簿" in install
    assert "最近项目" in install
    assert "不要添加这些动作" in install
    assert "可能在 Safari 打开" in install
    assert "错误编号" in callback
