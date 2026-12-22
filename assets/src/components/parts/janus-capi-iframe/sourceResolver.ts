import { withPreviewContextUrl } from '../../../phoenix/preview_context';

const INTERNAL_COURSE_LINK_PREFIX = '/course/link/';

const extractPageSlug = (href: string): { pageSlug: string; suffix: string } | null => {
  if (!href.startsWith(INTERNAL_COURSE_LINK_PREFIX)) {
    return null;
  }

  const withoutPrefix = href.slice(INTERNAL_COURSE_LINK_PREFIX.length);
  const pageSlug = withoutPrefix.split(/[?#]/)[0];

  if (!pageSlug) {
    return null;
  }

  return {
    pageSlug,
    suffix: withoutPrefix.slice(pageSlug.length),
  };
};

const resolveContextPath = (): string => {
  if (typeof window === 'undefined') {
    return '';
  }

  return window.location.pathname;
};

export const resolveAdaptiveIframeSource = (href?: string, pathname?: string): string => {
  if (!href) {
    return '';
  }

  const extracted = extractPageSlug(href);
  if (!extracted) {
    return href;
  }

  const { pageSlug, suffix } = extracted;
  const path = pathname ?? resolveContextPath();
  if (!path) {
    return href;
  }

  const authorPreviewMatch = path.match(/^\/authoring\/project\/([^/]+)\/preview\/[^/]+/);
  if (authorPreviewMatch?.[1]) {
    return `/authoring/project/${authorPreviewMatch[1]}/preview/${pageSlug}${suffix}`;
  }

  const authorResourceMatch = path.match(/^\/authoring\/project\/([^/]+)\/resource\/[^/]+/);
  if (authorResourceMatch?.[1]) {
    return `/authoring/project/${authorResourceMatch[1]}/preview/${pageSlug}${suffix}`;
  }

  const workspaceAuthorMatch = path.match(
    /^\/workspaces\/course_author\/([^/]+)\/curriculum\/[^/]+\/edit/,
  );
  if (workspaceAuthorMatch?.[1]) {
    return `/authoring/project/${workspaceAuthorMatch[1]}/preview/${pageSlug}${suffix}`;
  }

  // Delivery pages keep the tab's preview context, so the frame runs as the same preview user.
  const instructorPreviewMatch = path.match(/^\/sections\/([^/]+)\/instructor\/page\/[^/]+/);
  if (instructorPreviewMatch?.[1]) {
    return withPreviewContextUrl(
      `/sections/${instructorPreviewMatch[1]}/instructor/page/${pageSlug}${suffix}`,
    );
  }

  const sectionMatch = path.match(/^\/sections\/([^/]+)/);
  if (sectionMatch?.[1]) {
    return withPreviewContextUrl(`/sections/${sectionMatch[1]}/lesson/${pageSlug}${suffix}`);
  }

  return href;
};

export const sanitizeAdaptiveIframeFallbackHref = (href?: string): string => {
  if (typeof href !== 'string') {
    return '#';
  }

  const trimmed = href.trim();
  if (!trimmed.startsWith('/') || trimmed.startsWith('//')) {
    return '#';
  }

  const containsControlCharacter = [...trimmed].some((char) => {
    const code = char.charCodeAt(0);
    return code < 32 || code === 127;
  });

  if (trimmed.includes('\\') || containsControlCharacter) {
    return '#';
  }

  return trimmed;
};
