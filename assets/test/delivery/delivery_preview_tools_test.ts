import { shouldShowPreviewTools } from 'apps/delivery/Delivery';

const base = {
  previewMode: false,
  reviewMode: true,
  reviewingOwnAttempt: false,
  isInstructor: false,
  isAdmin: false,
  isAuthor: false,
};

describe('shouldShowPreviewTools', () => {
  it('shows the tools in preview mode', () => {
    expect(shouldShowPreviewTools({ ...base, previewMode: true, reviewMode: false })).toBe(true);
  });

  it("shows the tools when an instructor reviews someone else's attempt", () => {
    expect(shouldShowPreviewTools({ ...base, isInstructor: true })).toBe(true);
  });

  it("shows the tools when an admin or author reviews someone else's attempt", () => {
    expect(shouldShowPreviewTools({ ...base, isAdmin: true })).toBe(true);
    expect(shouldShowPreviewTools({ ...base, isAuthor: true })).toBe(true);
  });

  it('hides the tools when an instructor reviews their own attempt (Student Preview)', () => {
    expect(
      shouldShowPreviewTools({
        ...base,
        isInstructor: true,
        isAdmin: true,
        isAuthor: true,
        reviewingOwnAttempt: true,
      }),
    ).toBe(false);
  });

  it('hides the tools for learners reviewing their own attempt', () => {
    expect(shouldShowPreviewTools({ ...base, reviewingOwnAttempt: true })).toBe(false);
  });

  it('hides the tools outside preview and review', () => {
    expect(shouldShowPreviewTools({ ...base, reviewMode: false, isInstructor: true })).toBe(false);
  });
});
