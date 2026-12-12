import Foundation

enum DouyinMotionPageScript {
    static func source(workID: String, includeDiagnostics: Bool = true) -> String {
        guard !workID.isEmpty, workID.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "null" }
        return #"""
        (() => {
          const target = "\#(workID)";
          const verbose = \#(includeDiagnostics ? "true" : "false");
          if (!['/note/' + target, '/note/' + target + '/'].includes(location.pathname)) return null;
          const nodes = Array.from(document.querySelectorAll('script'));
          const diagnostics = {scriptCount: String(nodes.length), paceFScriptCount: String(nodes.filter(n => (n.textContent || '').includes('self.__pace_f.push')).length), targetAwemeFound: 'false', rscImageCount: '0', rscImagesWithVideo: '0', rscStatus: 'RSC TARGET NOT FOUND'};
          const body = document.body?.innerText || '';
          diagnostics.readyState = document.readyState || 'unknown';
          diagnostics.bodyTextLength = String(body.length);
          diagnostics.pagePath = location.pathname;
          diagnostics.pageKind = /Access Denied|安全验证|验证码|访问受限/i.test(body) ? 'ACCESS_RESTRICTED' : (nodes.some(n => (n.textContent || '').includes('_$jsvmprt')) ? 'JS_GATE' : 'PAGE');
          if (verbose) diagnostics.scriptSources = JSON.stringify(nodes.map(n => { try { const u = new URL(n.src); return u.origin + u.pathname; } catch { return n.id || 'inline'; } }));
          const urls = value => {
            if (typeof value === 'string') return /^https?:\/\//.test(value) ? [value] : [];
            if (Array.isArray(value)) return value.flatMap(urls);
            if (value && typeof value === 'object') return ['urlList','url_list','src','url'].flatMap(k => urls(value[k]));
            return [];
          };
          let visited = 0;
          const imagesFor = v => [v.image_post_info?.images, v.image_post_info?.image_list, v.images, v.image_list, v.image_infos, v.original_images].find(Array.isArray);
          const videoFor = image => {
            const video = {...(image.video || image.motion || {})};
            for (const key of ['play_addr_h264','play_addr','play_addr_lowbr','download_addr']) if (!video[key] && image[key]) video[key] = image[key];
            if (!video.play_addr && image.video_play_addr) video.play_addr = image.video_play_addr;
            if (!video.download_addr && image.video_download_addr) video.download_addr = image.video_download_addr;
            return video;
          };
          const find = (v, depth = 0) => {
            if (!v || typeof v !== 'object' || depth > 40 || ++visited > 30000) return null;
            if (String(v.awemeId || v.aweme_id || '') === target && imagesFor(v)) return {...v, images: imagesFor(v)};
            for (const child of Object.values(v)) { const found = find(child, depth + 1); if (found) return found; }
            return null;
          };
          // Read a balanced JSON array while respecting quoted strings and escaped braces. Never eval page text.
          const arrayAt = (text, start) => {
            let depth = 0, quoted = false, escaped = false;
            for (let i = start; i < text.length; i++) {
              const c = text[i];
              if (quoted) { if (escaped) escaped = false; else if (c === '\\') escaped = true; else if (c === '"') quoted = false; }
              else if (c === '"') quoted = true;
              else if (c === '[') depth++;
              else if (c === ']' && --depth === 0) { try { return JSON.parse(text.slice(start, i + 1)); } catch { return null; } }
            }
            return null;
          };
          let chunks = '';
          const root = typeof window !== 'undefined' ? window : globalThis;
          const runtimeFrames = Array.isArray(root.__pace_f) ? root.__pace_f : [];
          for (const frame of runtimeFrames) {
            if (Array.isArray(frame) && frame[0] === 1 && typeof frame[1] === 'string') chunks += frame[1];
            if (chunks.length > 4000000) break;
          }
          diagnostics.runtimeFrameCount = String(runtimeFrames.length);
          for (const node of nodes) {
            if (runtimeFrames.length) break;
            const text = node.textContent || '';
            let offset = 0;
            while ((offset = text.indexOf('self.__pace_f.push', offset)) >= 0) {
              const start = text.indexOf('[', offset); offset += 18;
              if (start < 0) break;
              const frame = arrayAt(text, start);
              if (Array.isArray(frame) && frame[0] === 1 && typeof frame[1] === 'string') chunks += frame[1];
              if (chunks.length > 4000000) break;
            }
            if (chunks.length > 4000000) break;
          }
          const decodedSamples = [];
          let unresolvedRSCSlides = [];
          const states = [root._ROUTER_DATA, root.__INITIAL_STATE__].filter(v => v && typeof v === 'object');
          for (const node of nodes) {
            if (!['RENDER_DATA','SIGI_STATE','__INITIAL_STATE__','__UNIVERSAL_DATA_FOR_REHYDRATION__'].includes(node.id)) continue;
            try { states.push(JSON.parse(node.id === 'RENDER_DATA' ? decodeURIComponent(node.textContent) : node.textContent)); } catch {}
          }
          for (const line of chunks.split('\n')) {
            const payload = line.slice(line.indexOf(':') + 1).trim();
            if (!payload.startsWith('[') && !payload.startsWith('{')) continue;
            try { states.push(JSON.parse(payload)); } catch {}
          }
          diagnostics.decodedStateCount = String(states.length);
          for (const decoded of states) {
            try {
              if (verbose && decodedSamples.length < 2 && JSON.stringify(decoded).length <= 250000) decodedSamples.push(decoded);
              const detail = find(decoded);
              if (detail) {
                diagnostics.targetAwemeFound = 'true'; diagnostics.rscImageCount = String(detail.images.length);
                diagnostics.rscImagesWithVideo = String(detail.images.filter(i => Object.keys(videoFor(i)).length).length);
                diagnostics.rscStatus = diagnostics.rscImagesWithVideo === '0' ? 'RSC IMAGES FOUND / VIDEO NONE' : 'RSC MOTION FOUND';
                if (diagnostics.rscImagesWithVideo !== '0') return JSON.stringify({workID: target, source: 'rsc', diagnostics, detailJSON: verbose ? JSON.stringify(detail) : undefined, slides: detail.images.map((image, sourceIndex) => ({
                sourceIndex, imageURLs: urls(image.urlList || image.url_list || image.url),
                resourceID: image.resourceId || image.resource_id || image.uri || null,
                livePhotoHint: image.is_live_photo === true || image.isLivePhoto === true || image.livePhoto === true || Number(image.live_photo_type || image.livePhotoType || image.clip_type || 0) > 0 || Object.keys(videoFor(image)).length > 0,
                videoJSON: JSON.stringify(videoFor(image))
                }))});
                if (verbose) diagnostics.detailJSON = JSON.stringify(detail);
                unresolvedRSCSlides = detail.images.map((image, sourceIndex) => ({sourceIndex,
                  imageURLs: urls(image.urlList || image.url_list || image.url),
                  resourceID: image.resourceId || image.resource_id || image.uri || null,
                  livePhotoHint: image.is_live_photo === true || image.isLivePhoto === true || image.livePhoto === true || Number(image.live_photo_type || image.livePhotoType || image.clip_type || 0) > 0,
                  videoJSON: JSON.stringify(videoFor(image))}));
              }
            } catch {}
          }
          const slides = Array.from(document.querySelectorAll('.dySwiperSlide')).map((slide, sourceIndex) => {
            const img = slide.querySelector('img'), video = slide.querySelector('video');
            const imageURLs = urls(img && (img.currentSrc || img.src));
            const videoURLs = urls(video && (video.currentSrc || video.querySelector('source')?.src || ''));
            if (verbose) diagnostics['DOM_slide_' + sourceIndex] = 'hasImg=' + !!img + ',hasVideo=' + !!video + ',img.currentSrc=' + !!img?.currentSrc + ',video.currentSrc=' + !!video?.currentSrc + ',source.src=' + !!video?.querySelector('source')?.src;
            return {sourceIndex, imageURLs, resourceID: null, livePhotoHint: !!video, videoJSON: JSON.stringify({playAddr: {urlList: videoURLs}})};
          });
          const detailJSON = verbose ? (diagnostics.detailJSON || JSON.stringify({targetAwemeFound: false, decodedPayloads: decodedSamples})) : undefined; delete diagnostics.detailJSON;
          if (!slides.length && unresolvedRSCSlides.length) return JSON.stringify({workID: target, source: 'rsc', slides: unresolvedRSCSlides, diagnostics, detailJSON});
          return JSON.stringify({workID: target, source: 'dom', slides, diagnostics, detailJSON});
        })()
        """#
    }
}
