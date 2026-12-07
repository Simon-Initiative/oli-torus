import React, { useEffect } from 'react';
import { act, render } from '@testing-library/react';
import { useDiscussion } from 'components/activities/directed-discussion/discussion/discussion-hook';
import * as DiscussionService from 'components/activities/directed-discussion/discussion/discussion-service';

jest.mock('components/activities/directed-discussion/discussion/discussion-channel', () => ({
  connectToDiscussionChannel: () => ({
    join: () => ({ receive: () => undefined }),
    on: () => undefined,
    leave: () => undefined,
  }),
}));

jest.mock('components/activities/directed-discussion/discussion/discussion-service', () => {
  const actual = jest.requireActual(
    'components/activities/directed-discussion/discussion/discussion-service',
  );

  return { ...actual, getPosts: jest.fn(), deletePost: jest.fn() };
});

const post: DiscussionService.Post = {
  id: 7,
  content: 'A post',
  user_name: 'Student',
  updated_at: '2026-12-04T10:00:00Z',
  user_id: 1,
  parent_post_id: null,
  thread_root_id: null,
  anonymous: false,
};

type Discussion = ReturnType<typeof useDiscussion>;

const Harness = ({ onRender }: { onRender: (discussion: Discussion) => void }) => {
  const discussion = useDiscussion('section', 3);
  useEffect(() => onRender(discussion));
  return null;
};

const renderDiscussion = async () => {
  let current: Discussion | undefined;
  render(<Harness onRender={(discussion) => (current = discussion)} />);
  await act(async () => undefined);
  return () => current as Discussion;
};

describe('useDiscussion deletePost', () => {
  beforeEach(() => {
    (DiscussionService.getPosts as jest.Mock).mockResolvedValue({
      threadedPosts: [DiscussionService.postToThreadedPost(post)],
      currentUserId: 1,
    });

    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });

  afterEach(() => jest.restoreAllMocks());

  it('removes the post when the server deleted it', async () => {
    (DiscussionService.deletePost as jest.Mock).mockResolvedValue({ result: 'success' });
    const discussion = await renderDiscussion();

    await act(async () => {
      await discussion().deletePost(post.id);
    });

    expect(discussion().posts).toEqual([]);
  });

  it('keeps the post when the deletion failed', async () => {
    (DiscussionService.deletePost as jest.Mock).mockResolvedValue({ result: 'failure' });
    const discussion = await renderDiscussion();

    await act(async () => {
      await discussion().deletePost(post.id);
    });

    expect(discussion().posts.map((p) => p.id)).toEqual([post.id]);
    expect(discussion().loading).toBe(false);
  });

  it('keeps the post when the deletion request rejects', async () => {
    (DiscussionService.deletePost as jest.Mock).mockRejectedValue(new Error('network'));
    const discussion = await renderDiscussion();

    await act(async () => {
      await discussion().deletePost(post.id);
    });

    expect(discussion().posts.map((p) => p.id)).toEqual([post.id]);
    expect(discussion().loading).toBe(false);
  });
});
