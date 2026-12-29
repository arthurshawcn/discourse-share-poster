import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import DButton from "discourse/components/d-button";
import DModal from "discourse/components/d-modal";
import { ajax } from "discourse/lib/ajax";
import { apiInitializer } from "discourse/lib/api";
import createQRCode from "../../lib/qrcode-min";

const POSTER_WIDTH = 750;
const POSTER_DPR = 2;
const PADDING_X = 48;
const CONTENT_WIDTH = POSTER_WIDTH - PADDING_X * 2;
const TOP_BAR_HEIGHT = 8;
const QR_BOX_SIZE = 160;
const QR_QUIET_MODULES = 4;
const FOOTER_GAP = 32;
const FOOTER_TEXT_WIDTH = CONTENT_WIDTH - QR_BOX_SIZE - FOOTER_GAP;
const CACHE_SAFETY_MS = 60 * 1000;
const HANGING_PUNCT_TOLERANCE = 24;
const DAY_MS = 24 * 60 * 60 * 1000;
const FONT_FAMILY =
  '-apple-system, BlinkMacSystemFont, "PingFang SC", "PingFang HK", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", system-ui, sans-serif';
const NO_LINE_START = new Set([
  "，",
  "。",
  "！",
  "？",
  "；",
  "：",
  "、",
  "》",
  "」",
  "』",
  "】",
  "）",
  "”",
  "’",
  ".",
  ",",
  "!",
  "?",
  ";",
  ":",
  ")",
  "]",
  "}",
  "%",
]);

function sanitizeHexColor(value, fallback = "#1a2b4c") {
  const candidate = String(value || "").trim();
  if (/^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(candidate)) {
    return candidate;
  }
  return fallback;
}

function isHttpUrl(value) {
  const candidate = String(value || "").trim();
  return /^https?:\/\/\S+$/i.test(candidate);
}

function readInviteCache(cacheKey) {
  try {
    const raw = window.localStorage.getItem(cacheKey);
    if (!raw) {
      return null;
    }
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed.url !== "string" || !isHttpUrl(parsed.url)) {
      return null;
    }
    const expiresAtMs = Date.parse(parsed.expiresAt);
    if (!Number.isFinite(expiresAtMs) || expiresAtMs <= Date.now() + CACHE_SAFETY_MS) {
      window.localStorage.removeItem(cacheKey);
      return null;
    }
    return {
      url: parsed.url,
      expiresAt: parsed.expiresAt,
    };
  } catch {
    return null;
  }
}

function writeInviteCache(cacheKey, url, expiresAt) {
  try {
    window.localStorage.setItem(cacheKey, JSON.stringify({ url, expiresAt }));
  } catch {
    // Ignore storage quota or private-browsing errors
  }
}

function getFallbackUrl(post) {
  const configured = String(settings.fallback_invite_url || "").trim();
  if (isHttpUrl(configured)) {
    return configured;
  }
  const postNumber = post?.post_number || 1;
  return `${window.location.origin}/t/${post.topic_id}/${postNumber}`;
}

async function resolveShareUrl(post, currentUser, siteSettings) {
  const canInvite = Boolean(
    currentUser &&
      (currentUser.admin || currentUser.staff || currentUser.can_invite_to_forum)
  );

  if (!canInvite || !post?.topic_id) {
    return {
      url: getFallbackUrl(post),
      isPersonalInvite: false,
    };
  }

  const cacheKey = `share_invite_${currentUser.id}_${post.topic_id}`;
  const cached = readInviteCache(cacheKey);
  if (cached) {
    return {
      url: cached.url,
      isPersonalInvite: true,
    };
  }

  const configuredMaxUses = Math.max(
    1,
    parseInt(settings.invite_max_uses, 10) || 15
  );
  const siteMaxUses = parseInt(
    currentUser.staff
      ? siteSettings?.invite_link_max_redemptions_limit
      : siteSettings?.invite_link_max_redemptions_limit_users,
    10
  );
  const effectiveMaxUses =
    Number.isFinite(siteMaxUses) && siteMaxUses > 0
      ? Math.min(configuredMaxUses, siteMaxUses)
      : configuredMaxUses;

  const expireDays = Math.max(
    1,
    parseInt(settings.invite_expire_days, 10) || 30
  );
  const expiresAt = new Date(Date.now() + expireDays * DAY_MS).toISOString();

  const extractInviteUrl = (res) => {
    if (res?.link && isHttpUrl(res.link)) {
      return res.link;
    }
    if (res?.invite_key) {
      return `${window.location.origin}/invites/${res.invite_key}`;
    }
    return null;
  };

  try {
    const res = await ajax("/invites.json", {
      type: "POST",
      data: {
        topic_id: post.topic_id,
        max_redemptions_allowed: effectiveMaxUses,
        expires_at: expiresAt,
        skip_email: true,
      },
    });
    const url = extractInviteUrl(res);
    if (url) {
      writeInviteCache(cacheKey, url, res?.expires_at || expiresAt);
      return { url, isPersonalInvite: true };
    }
  } catch (err) {
    // If site policy rejects custom max_redemptions_allowed / expires_at with 422,
    // retry once with minimal payload so topic binding still succeeds.
    if (err?.jqXHR?.status === 422) {
      try {
        const fallbackRes = await ajax("/invites.json", {
          type: "POST",
          data: {
            topic_id: post.topic_id,
            skip_email: true,
          },
        });
        const url = extractInviteUrl(fallbackRes);
        if (url) {
          const safeExpiry =
            fallbackRes?.expires_at ||
            new Date(Date.now() + 7 * DAY_MS).toISOString();
          writeInviteCache(cacheKey, url, safeExpiry);
          return { url, isPersonalInvite: true };
        }
      } catch {
        // Silently degrade to Track B
      }
    }
  }

  return {
    url: getFallbackUrl(post),
    isPersonalInvite: false,
  };
}

function normalizeDocText(root) {
  const clone = root.cloneNode(true);
  clone.querySelectorAll("br").forEach((br) => br.replaceWith(" "));
  clone
    .querySelectorAll("p, li, blockquote, h1, h2, h3, h4, h5, h6, pre")
    .forEach((block) => {
      block.append(" ");
    });
  return (clone.textContent || "")
    .replace(/\u00a0/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function extractPlainExcerpt(cookedHtml, maxLength) {
  const limit = Math.max(40, parseInt(maxLength, 10) || 240);
  if (!cookedHtml) {
    return "点击或扫码查看完整图文内容";
  }

  try {
    const doc = new DOMParser().parseFromString(cookedHtml, "text/html");
    const noisySelectors = [
      "script",
      "style",
      ".meta",
      ".lightbox-wrapper .meta",
      ".quote .title",
      ".cooked-selection-barrier",
    ];
    doc
      .querySelectorAll(noisySelectors.join(","))
      .forEach((node) => node.remove());

    // Preserve Unicode emoji glyphs while discarding :shortcode: fallback alt text
    doc.querySelectorAll("img.emoji").forEach((img) => {
      const alt = (img.getAttribute("alt") || "").trim();
      if (alt && !/^:[^:\s]+:$/.test(alt)) {
        img.replaceWith(alt);
      } else {
        img.remove();
      }
    });

    // Prefer stripping quoted replies; fall back to quote body (without .quote .title) if empty
    const bodyWithoutQuotes = doc.body.cloneNode(true);
    bodyWithoutQuotes
      .querySelectorAll("aside.quote")
      .forEach((node) => node.remove());

    const normalized =
      normalizeDocText(bodyWithoutQuotes) || normalizeDocText(doc.body);

    if (!normalized) {
      return "点击或扫码查看完整图文内容";
    }

    const chars = Array.from(normalized);
    if (chars.length <= limit) {
      return normalized;
    }
    return `${chars.slice(0, limit).join("").trimEnd()}…`;
  } catch {
    return "点击或扫码查看完整图文内容";
  }
}

function formatPostDate(createdAt) {
  if (!createdAt) {
    return "";
  }
  const date = new Date(createdAt);
  if (Number.isNaN(date.getTime())) {
    return "";
  }
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

function tokenizeMixedText(text) {
  const tokens = [];
  const regex = /[A-Za-z0-9@#._:/?&=+-]+|\s+|./gu;
  let match;
  while ((match = regex.exec(text)) !== null) {
    tokens.push(match[0]);
  }
  return tokens;
}

function wrapMixedText(ctx, text, maxWidth, maxLines = Infinity) {
  const raw = String(text || "").replace(/\s+/g, " ").trim();
  if (!raw) {
    return [];
  }

  const tokens = tokenizeMixedText(raw);
  const lines = [];
  let current = "";
  let truncated = false;

  const pushLine = (line) => {
    lines.push(line.trimEnd());
    if (lines.length >= maxLines) {
      truncated = true;
      return false;
    }
    return true;
  };

  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    if (/^\s+$/.test(token) && !current) {
      continue;
    }

    const candidate = current + token;
    if (ctx.measureText(candidate).width <= maxWidth) {
      current = candidate;
      continue;
    }

    // Handle CJK/Latin closing punctuation prohibition with a capped hanging tolerance
    if (NO_LINE_START.has(token) && current) {
      if (ctx.measureText(candidate).width <= maxWidth + HANGING_PUNCT_TOLERANCE) {
        current = candidate;
        continue;
      }
      const chars = Array.from(current);
      if (chars.length > 1) {
        const head = chars.slice(0, -1).join("");
        const carry = chars[chars.length - 1];
        if (!pushLine(head)) {
          current = "";
          break;
        }
        current = carry + token;
        continue;
      }
    }

    // Break an oversized single word (e.g., long URL/identifier) character by character
    if (!current || /^\s+$/.test(current)) {
      let chunk = "";
      for (const ch of Array.from(token)) {
        if (chunk && ctx.measureText(chunk + ch).width > maxWidth) {
          if (!pushLine(chunk)) {
            break;
          }
          chunk = ch;
        } else {
          chunk += ch;
        }
      }
      if (truncated) {
        current = "";
        break;
      }
      current = chunk;
      continue;
    }

    if (!pushLine(current)) {
      current = "";
      break;
    }
    current = /^\s+$/.test(token) ? "" : token;
  }

  if (!truncated && current.trim()) {
    lines.push(current.trimEnd());
  }

  // If truncated with remaining content, append ellipsis to the last line safely
  if (truncated && lines.length > 0) {
    let last = lines[lines.length - 1];
    while (last.length > 0 && ctx.measureText(`${last}…`).width > maxWidth) {
      last = Array.from(last).slice(0, -1).join("");
    }
    lines[lines.length - 1] = `${last.trimEnd()}…`;
  }

  return lines;
}

function drawRoundedRect(ctx, x, y, width, height, radius) {
  const r = Math.min(radius, width / 2, height / 2);
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + width, y, x + width, y + height, r);
  ctx.arcTo(x + width, y + height, x, y + height, r);
  ctx.arcTo(x, y + height, x, y, r);
  ctx.arcTo(x, y, x + width, y, r);
  ctx.closePath();
}

function renderPosterCanvas(canvas, payload) {
  const {
    siteName,
    title,
    author,
    dateText,
    postNumber,
    excerpt,
    qrUrl,
    footerTip,
    footerSub,
    inviterLine,
    accentColor,
  } = payload;

  const ctx = canvas.getContext("2d");
  if (!ctx) {
    throw new Error("Canvas 2D context is unavailable.");
  }

  // Pass 1: Measure wrapped text blocks using logical coordinates
  const fontSite = `600 22px ${FONT_FAMILY}`;
  const fontTitle = `700 36px ${FONT_FAMILY}`;
  const fontMeta = `400 22px ${FONT_FAMILY}`;
  const fontBody = `400 26px ${FONT_FAMILY}`;
  const fontFooterMain = `700 25px ${FONT_FAMILY}`;
  const fontFooterSub = `400 20px ${FONT_FAMILY}`;
  const fontInviter = `500 20px ${FONT_FAMILY}`;

  const lineHeightTitle = 50;
  const lineHeightBody = 42;
  const lineHeightFooterMain = 36;
  const lineHeightFooterSub = 30;
  const lineHeightInviter = 30;

  ctx.font = fontSite;
  const siteLine = wrapMixedText(ctx, siteName, CONTENT_WIDTH, 1)[0] || "";

  ctx.font = fontTitle;
  const titleLines = wrapMixedText(ctx, title, CONTENT_WIDTH, 3);

  const metaParts = [author];
  if (dateText) {
    metaParts.push(dateText);
  }
  if (postNumber && postNumber > 1) {
    metaParts.push(`#${postNumber}`);
  }
  ctx.font = fontMeta;
  const metaLine =
    wrapMixedText(ctx, metaParts.join(" · "), CONTENT_WIDTH, 1)[0] || "";

  ctx.font = fontBody;
  const bodyLines = wrapMixedText(ctx, excerpt, CONTENT_WIDTH, 14);

  ctx.font = fontFooterMain;
  const footerTipLines = wrapMixedText(ctx, footerTip, FOOTER_TEXT_WIDTH, 2);

  ctx.font = fontFooterSub;
  const footerSubLines = wrapMixedText(ctx, footerSub, FOOTER_TEXT_WIDTH, 3);

  ctx.font = fontInviter;
  const inviterLines = inviterLine
    ? wrapMixedText(ctx, inviterLine, FOOTER_TEXT_WIDTH, 2)
    : [];

  // Compute adaptive vertical layout
  let y = TOP_BAR_HEIGHT + 44; // top bar + top padding
  const siteY = y;
  y += 40;

  const titleStartY = y;
  y += Math.max(1, titleLines.length) * lineHeightTitle + 20;

  const metaY = y;
  y += 48;

  const bodyStartY = y;
  y += Math.max(1, bodyLines.length) * lineHeightBody + 40;

  const dividerY = y;
  y += 38;

  const footerTopY = y;
  const footerTextHeight =
    footerTipLines.length * lineHeightFooterMain +
    (footerSubLines.length ? 10 + footerSubLines.length * lineHeightFooterSub : 0) +
    (inviterLines.length ? 12 + inviterLines.length * lineHeightInviter : 0);
  const footerHeight = Math.max(QR_BOX_SIZE, footerTextHeight);
  const totalHeight = Math.ceil(footerTopY + footerHeight + 48);

  // Resize canvas backing store for crisp 2x rendering
  canvas.width = POSTER_WIDTH * POSTER_DPR;
  canvas.height = totalHeight * POSTER_DPR;

  ctx.setTransform(POSTER_DPR, 0, 0, POSTER_DPR, 0, 0);
  ctx.textBaseline = "top";
  ctx.imageSmoothingEnabled = false;

  // Background
  ctx.fillStyle = "#ffffff";
  ctx.fillRect(0, 0, POSTER_WIDTH, totalHeight);

  // Top accent bar (8px tall)
  ctx.fillStyle = accentColor;
  ctx.fillRect(0, 0, POSTER_WIDTH, TOP_BAR_HEIGHT);

  // Site name header
  ctx.font = fontSite;
  ctx.fillStyle = accentColor;
  ctx.fillText(siteLine, PADDING_X, siteY);

  // Title
  ctx.font = fontTitle;
  ctx.fillStyle = "#0f172a";
  titleLines.forEach((line, idx) => {
    ctx.fillText(line, PADDING_X, titleStartY + idx * lineHeightTitle);
  });

  // Meta row (author + date + optional floor number)
  ctx.font = fontMeta;
  ctx.fillStyle = "#64748b";
  ctx.fillText(metaLine, PADDING_X, metaY);

  // Body excerpt
  ctx.font = fontBody;
  ctx.fillStyle = "#334155";
  bodyLines.forEach((line, idx) => {
    ctx.fillText(line, PADDING_X, bodyStartY + idx * lineHeightBody);
  });

  // Light gray dashed divider
  ctx.save();
  ctx.strokeStyle = "#d8dee6";
  ctx.lineWidth = 1.5;
  ctx.setLineDash([6, 6]);
  ctx.beginPath();
  ctx.moveTo(PADDING_X, dividerY);
  ctx.lineTo(POSTER_WIDTH - PADDING_X, dividerY);
  ctx.stroke();
  ctx.restore();

  // Footer left text column (vertically centered alongside QR box)
  let fy = footerTopY + Math.max(0, (footerHeight - footerTextHeight) / 2);

  ctx.font = fontFooterMain;
  ctx.fillStyle = "#0f172a";
  footerTipLines.forEach((line) => {
    ctx.fillText(line, PADDING_X, fy);
    fy += lineHeightFooterMain;
  });

  if (footerSubLines.length) {
    fy += 10;
    ctx.font = fontFooterSub;
    ctx.fillStyle = "#475569";
    footerSubLines.forEach((line) => {
      ctx.fillText(line, PADDING_X, fy);
      fy += lineHeightFooterSub;
    });
  }

  if (inviterLines.length) {
    fy += 12;
    ctx.font = fontInviter;
    ctx.fillStyle = accentColor;
    inviterLines.forEach((line) => {
      ctx.fillText(line, PADDING_X, fy);
      fy += lineHeightInviter;
    });
  }

  // Footer right QR code (160x160 logical px, EC Level M, >= 4-module pure white quiet zone)
  const qrX = POSTER_WIDTH - PADDING_X - QR_BOX_SIZE;
  const qrY = footerTopY + Math.max(0, (footerHeight - QR_BOX_SIZE) / 2);

  ctx.save();
  ctx.fillStyle = "#ffffff";
  ctx.strokeStyle = "#e2e8f0";
  ctx.lineWidth = 1;
  drawRoundedRect(ctx, qrX, qrY, QR_BOX_SIZE, QR_BOX_SIZE, 6);
  ctx.fill();
  ctx.stroke();
  ctx.restore();

  const qr = createQRCode(qrUrl, "M");
  const totalModules = qr.moduleCount + QR_QUIET_MODULES * 2;
  const boxPx = QR_BOX_SIZE * POSTER_DPR;
  const boxOriginXPx = Math.round(qrX * POSTER_DPR);
  const boxOriginYPx = Math.round(qrY * POSTER_DPR);
  const cellPx = Math.max(1, Math.floor(boxPx / totalModules));
  const drawSizePx = totalModules * cellPx;
  const offsetXPx = boxOriginXPx + Math.floor((boxPx - drawSizePx) / 2);
  const offsetYPx = boxOriginYPx + Math.floor((boxPx - drawSizePx) / 2);

  // Switch to integer physical pixels so QR modules have zero sub-pixel anti-aliasing blur
  ctx.save();
  ctx.setTransform(1, 0, 0, 1, 0, 0);
  ctx.fillStyle = "#ffffff";
  ctx.fillRect(offsetXPx, offsetYPx, drawSizePx, drawSizePx);

  ctx.fillStyle = "#000000";
  const quietOffsetPx = QR_QUIET_MODULES * cellPx;
  for (let row = 0; row < qr.moduleCount; row++) {
    for (let col = 0; col < qr.moduleCount; col++) {
      if (qr.isDark(row, col)) {
        ctx.fillRect(
          offsetXPx + quietOffsetPx + col * cellPx,
          offsetYPx + quietOffsetPx + row * cellPx,
          cellPx,
          cellPx
        );
      }
    }
  }
  ctx.restore();
}

function canvasToPngBlob(canvas) {
  return new Promise((resolve, reject) => {
    if (!canvas || typeof canvas.toBlob !== "function") {
      reject(new Error("Canvas export is not supported."));
      return;
    }
    canvas.toBlob((blob) => {
      if (blob) {
        resolve(blob);
      } else {
        reject(new Error("Failed to encode poster PNG."));
      }
    }, "image/png");
  });
}

class SharePosterModal extends Component {
  @service currentUser;
  @service siteSettings;

  @tracked isLoading = true;
  @tracked isPersonalInvite = false;
  @tracked previewUrl = "";
  @tracked copied = false;
  @tracked feedbackMessage = "";
  @tracked feedbackIsError = false;

  #posterBlob = null;
  #copiedTimer = null;

  willDestroy() {
    super.willDestroy(...arguments);
    if (this.#copiedTimer) {
      clearTimeout(this.#copiedTimer);
      this.#copiedTimer = null;
    }
    this.#revokePreviewUrl();
    this.#posterBlob = null;
  }

  #revokePreviewUrl() {
    if (this.previewUrl) {
      URL.revokeObjectURL(this.previewUrl);
      this.previewUrl = "";
    }
  }

  get post() {
    return this.args.model?.post;
  }

  get badgeLabel() {
    return this.isPersonalInvite ? "专属邀请直达码" : "通用邀请 / 原帖直达码";
  }

  get badgeClass() {
    return this.isPersonalInvite
      ? "share-poster-badge is-personal"
      : "share-poster-badge is-fallback";
  }

  get isExportDisabled() {
    return this.isLoading || !this.previewUrl;
  }

  setupPreview = modifier(() => {
    this.#generatePoster();
  });

  async #generatePoster() {
    this.isLoading = true;
    this.feedbackMessage = "";
    this.feedbackIsError = false;
    this.#posterBlob = null;
    this.#revokePreviewUrl();

    const post = this.post;
    if (!post) {
      this.isLoading = false;
      this.feedbackMessage = "未获取到帖子数据，请刷新后重试。";
      this.feedbackIsError = true;
      return;
    }

    try {
      const { url, isPersonalInvite } = await resolveShareUrl(
        post,
        this.currentUser,
        this.siteSettings
      );

      if (this.isDestroyed || this.isDestroying) {
        return;
      }

      const siteName =
        this.siteSettings?.title || document.title || "Community";
      const title = post.topic?.title || document.title || siteName;
      const author = post.name || post.username || "社区成员";
      const dateText = formatPostDate(post.created_at);
      const excerpt = extractPlainExcerpt(
        post.cooked,
        settings.max_excerpt_length
      );
      const footerTip =
        String(settings.footer_tip_text || "").trim() ||
        "长按扫码 · 受邀加入完整讨论";
      const footerSub =
        String(settings.footer_sub_text || "").trim() ||
        "填写邮箱即可注册（未收到请查垃圾箱）";
      const showWatermark =
        isPersonalInvite &&
        settings.show_inviter_watermark &&
        this.currentUser?.username;
      const inviterLine = showWatermark
        ? `由 @${this.currentUser.username} 邀请加入`
        : "";
      const accentColor = sanitizeHexColor(
        settings.brand_accent_color,
        "#1a2b4c"
      );

      const canvas = document.createElement("canvas");
      renderPosterCanvas(canvas, {
        siteName,
        title,
        author,
        dateText,
        postNumber: post.post_number,
        excerpt,
        qrUrl: url,
        footerTip,
        footerSub,
        inviterLine,
        accentColor,
      });

      const blob = await canvasToPngBlob(canvas);
      if (this.isDestroyed || this.isDestroying) {
        return;
      }

      this.#revokePreviewUrl();
      this.#posterBlob = blob;
      this.previewUrl = URL.createObjectURL(blob);
      this.isPersonalInvite = isPersonalInvite;
    } catch {
      if (this.isDestroyed || this.isDestroying) {
        return;
      }
      this.#posterBlob = null;
      this.#revokePreviewUrl();
      this.feedbackMessage = "海报生成失败，请稍后再试。";
      this.feedbackIsError = true;
    } finally {
      if (!this.isDestroyed && !this.isDestroying) {
        this.isLoading = false;
      }
    }
  }

  @action
  downloadPoster() {
    if (!this.#posterBlob || !this.post) {
      return;
    }

    try {
      const objectUrl = URL.createObjectURL(this.#posterBlob);
      const link = document.createElement("a");
      link.href = objectUrl;
      link.download = `post-${this.post.topic_id}-${this.post.post_number || 1}.png`;
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
      setTimeout(() => URL.revokeObjectURL(objectUrl), 1000);
      this.feedbackMessage = "";
      this.feedbackIsError = false;
    } catch {
      this.feedbackMessage = "导出图片失败，请长按海报图片保存。";
      this.feedbackIsError = true;
    }
  }

  @action
  async copyPoster() {
    if (!this.#posterBlob) {
      return;
    }

    if (
      !navigator.clipboard ||
      typeof navigator.clipboard.write !== "function" ||
      typeof window.ClipboardItem === "undefined"
    ) {
      this.feedbackMessage =
        "当前浏览器不支持直接复制图片，请点击「下载 PNG」或长按保存。";
      this.feedbackIsError = true;
      return;
    }

    try {
      // Invoke clipboard.write synchronously within the click gesture so Safari/iOS WebKit
      // preserves transient user activation.
      await navigator.clipboard.write([
        new window.ClipboardItem({ "image/png": this.#posterBlob }),
      ]);
      this.copied = true;
      this.feedbackMessage = "";
      this.feedbackIsError = false;

      if (this.#copiedTimer) {
        clearTimeout(this.#copiedTimer);
      }
      this.#copiedTimer = setTimeout(() => {
        if (!this.isDestroyed && !this.isDestroying) {
          this.copied = false;
        }
      }, 2000);
    } catch {
      this.feedbackMessage =
        "当前浏览器不支持直接复制图片，请点击「下载 PNG」或长按保存。";
      this.feedbackIsError = true;
    }
  }

  <template>
    <DModal
      class="share-poster-modal"
      @closeModal={{@closeModal}}
      @title="分享海报"
    >
      <:body>
        <div class="share-poster-preview" {{this.setupPreview}}>
          {{#if this.previewUrl}}
            <img
              class="share-poster-image {{if this.isLoading 'is-loading'}}"
              src={{this.previewUrl}}
              alt="分享海报预览"
            />
          {{/if}}
          {{#if this.isLoading}}
            <div class="share-poster-loading" role="status" aria-live="polite">
              <span class="share-poster-spinner"></span>
              <span>正在生成海报…</span>
            </div>
          {{/if}}
        </div>

        {{#unless this.isLoading}}
          {{#if this.previewUrl}}
            <div class="share-poster-status">
              <span class={{this.badgeClass}}>{{this.badgeLabel}}</span>
              <span>点击「下载 PNG」或长按保存分享</span>
            </div>
          {{/if}}
        {{/unless}}

        {{#if this.feedbackMessage}}
          <p
            class="share-poster-feedback
              {{if this.feedbackIsError 'is-error'}}"
            role="status"
          >
            {{this.feedbackMessage}}
          </p>
        {{/if}}
      </:body>

      <:footer>
        <div class="share-poster-modal__footer">
          <DButton
            class="btn-default"
            @action={{this.copyPoster}}
            @disabled={{this.isExportDisabled}}
            @icon={{if this.copied "check" "copy"}}
            @translatedLabel={{if this.copied "已复制" "复制图片"}}
          />
          <DButton
            class="btn-primary"
            @action={{this.downloadPoster}}
            @disabled={{this.isExportDisabled}}
            @icon="download"
            @translatedLabel="下载 PNG"
          />
        </div>
      </:footer>
    </DModal>
  </template>
}

class SharePosterButton extends Component {
  @service modal;

  @action
  openModal() {
    this.modal.show(SharePosterModal, {
      model: {
        post: this.args.post,
      },
    });
  }

  <template>
    <DButton
      class="post-action-menu__share-poster share-poster-btn"
      ...attributes
      @action={{this.openModal}}
      @icon="image"
      @translatedAriaLabel="生成分享海报"
      @translatedLabel={{if @showLabel "海报"}}
      @translatedTitle="生成分享海报"
    />
  </template>
}

export default apiInitializer("1.34.0", (api) => {
  api.registerValueTransformer(
    "post-menu-buttons",
    ({ value: dag, context: { post, buttonKeys } }) => {
      if (!post || !post.topic_id) {
        return dag;
      }

      // Skip private messages, deleted posts, small actions, and whispers
      if (
        post.topic?.isPrivateMessage ||
        post.topic?.archetype === "private_message" ||
        post.deleted_at ||
        post.post_type === 3 ||
        post.post_type === 4
      ) {
        return dag;
      }

      const afterKeys = [buttonKeys.SHARE, buttonKeys.COPY_LINK].filter(Boolean);
      const position = {};
      if (afterKeys.length > 0) {
        position.after = afterKeys;
      }
      if (buttonKeys.SHOW_MORE) {
        position.before = buttonKeys.SHOW_MORE;
      }

      dag.add("share-poster", SharePosterButton, position);
      return dag;
    }
  );
});
