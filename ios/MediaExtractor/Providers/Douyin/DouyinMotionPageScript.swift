import Foundation

enum DouyinMotionPageScript {
    static func source(workID: String) -> String {
        guard !workID.isEmpty, workID.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "null" }
        return #"""
        (() => {
          const target = "\#(workID)";
          if (!['/note/' + target, '/note/' + target + '/'].includes(location.pathname)) return null;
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
          for (const node of document.querySelectorAll('script')) {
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
          for (const line of chunks.split('\n')) {
            const payload = line.slice(line.indexOf(':') + 1).trim();
            if (!payload.startsWith('[') && !payload.startsWith('{')) continue;
            try {
              const detail = find(JSON.parse(payload));
              if (detail) return JSON.stringify({workID: target, source: 'rsc', slides: detail.images.map((image, sourceIndex) => ({
                sourceIndex, imageURLs: urls(image.urlList || image.url_list || image.url),
                resourceID: image.resourceId || image.resource_id || image.uri || null,
                videoJSON: JSON.stringify(image.video || {})
              }))});
            } catch {}
          }
          const slides = Array.from(document.querySelectorAll('.dySwiperSlide')).map((slide, sourceIndex) => {
            const img = slide.querySelector('img'), video = slide.querySelector('video');
            const imageURLs = urls(img && (img.currentSrc || img.src));
            const videoURLs = urls(video && (video.currentSrc || video.querySelector('source')?.src || ''));
            return {sourceIndex, imageURLs, resourceID: null, videoJSON: JSON.stringify({playAddr: {urlList: videoURLs}})};
          });
          return slides.length ? JSON.stringify({workID: target, source: 'dom', slides}) : null;
        })()
        """#
    }
}
