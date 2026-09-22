import Foundation

enum DouyinMotionPageScript {
    static func source(workID: String) -> String {
        guard !workID.isEmpty, workID.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "null" }
        return #"""
        (() => {
          const target = "\#(workID)";
          if (!['/note/' + target, '/note/' + target + '/'].includes(location.pathname)) return null;
          const nodes = Array.from(document.querySelectorAll('script'));
          const diagnostics = {scriptCount: String(nodes.length), paceFScriptCount: String(nodes.filter(n => (n.textContent || '').includes('self.__pace_f.push')).length), targetAwemeFound: 'false', rscImageCount: '0', rscImagesWithVideo: '0', rscStatus: 'RSC TARGET NOT FOUND'};
          const urls = value => {
            if (typeof value === 'string') return /^https?:\/\//.test(value) ? [value] : [];
            if (Array.isArray(value)) return value.flatMap(urls);
            if (value && typeof value === 'object') return ['urlList','url_list','src','url'].flatMap(k => urls(value[k]));
            return [];
          };
          let visited = 0;
          const find = (v, depth = 0) => {
            if (!v || typeof v !== 'object' || depth > 40 || ++visited > 30000) return null;
            if (String(v.awemeId || v.aweme_id || '') === target && Array.isArray(v.images)) return v;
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
          for (const node of nodes) {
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
          for (const line of chunks.split('\n')) {
            const payload = line.slice(line.indexOf(':') + 1).trim();
            if (!payload.startsWith('[') && !payload.startsWith('{')) continue;
            try {
              const decoded = JSON.parse(payload);
              if (decodedSamples.length < 2 && payload.length <= 250000) decodedSamples.push(decoded);
              const detail = find(decoded);
              if (detail) {
                diagnostics.targetAwemeFound = 'true'; diagnostics.rscImageCount = String(detail.images.length);
                diagnostics.rscImagesWithVideo = String(detail.images.filter(i => i.video && Object.keys(i.video).length).length);
                diagnostics.rscStatus = diagnostics.rscImagesWithVideo === '0' ? 'RSC IMAGES FOUND / VIDEO NONE' : 'RSC MOTION FOUND';
                if (diagnostics.rscImagesWithVideo !== '0') return JSON.stringify({workID: target, source: 'rsc', diagnostics, detailJSON: JSON.stringify(detail), slides: detail.images.map((image, sourceIndex) => ({
                sourceIndex, imageURLs: urls(image.urlList || image.url_list || image.url),
                resourceID: image.resourceId || image.resource_id || image.uri || null,
                videoJSON: JSON.stringify(image.video || {})
                }))});
                diagnostics.detailJSON = JSON.stringify(detail);
              }
            } catch {}
          }
          const slides = Array.from(document.querySelectorAll('.dySwiperSlide')).map((slide, sourceIndex) => {
            const img = slide.querySelector('img'), video = slide.querySelector('video');
            const imageURLs = urls(img && (img.currentSrc || img.src));
            const videoURLs = urls(video && (video.currentSrc || video.querySelector('source')?.src || ''));
            diagnostics['DOM_slide_' + sourceIndex] = 'hasImg=' + !!img + ',hasVideo=' + !!video + ',img.currentSrc=' + !!img?.currentSrc + ',video.currentSrc=' + !!video?.currentSrc + ',source.src=' + !!video?.querySelector('source')?.src;
            return {sourceIndex, imageURLs, resourceID: null, videoJSON: JSON.stringify({playAddr: {urlList: videoURLs}})};
          });
          const detailJSON = diagnostics.detailJSON || JSON.stringify({targetAwemeFound: false, decodedPayloads: decodedSamples}); delete diagnostics.detailJSON;
          return JSON.stringify({workID: target, source: 'dom', slides, diagnostics, detailJSON});
        })()
        """#
    }
}
