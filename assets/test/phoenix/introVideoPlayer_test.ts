import { VideoPlayer } from 'hooks/video_player';

jest.mock('data/persistence/xapi', () => ({ emit_delivery: jest.fn() }));

test('playing a YouTube intro after navigating back emits once', () => {
  const track = jest.fn();
  window.TorusAnalytics = { context: {}, pageView: jest.fn(), track };

  function mountPlayer() {
    document.body.innerHTML = `
      <div id="student_video_wrapper">
        <video id="cloud_video"></video>
        <iframe id="youtube_video"></iframe>
      </div>
    `;
    const iframe = document.querySelector('iframe')!;
    iframe.requestFullscreen = jest.fn();
    const hook = { ...VideoPlayer };
    hook.mounted();
    return { hook, iframe };
  }

  const first = mountPlayer();
  first.hook.destroyed();
  const second = mountPlayer();
  try {
    window.dispatchEvent(
      new CustomEvent('phx:play_video', {
        detail: { video_url: 'https://youtu.be/abcdefghijk', section_id: 1, module_resource_id: 2 },
      }),
    );

    expect(first.iframe.requestFullscreen).not.toHaveBeenCalled();
    expect(second.iframe.requestFullscreen).toHaveBeenCalledTimes(1);
    expect(track).toHaveBeenCalledTimes(1);
    expect(track).toHaveBeenCalledWith('video_started', { video_source: 'youtube' });
  } finally {
    second.hook.destroyed();
    delete window.TorusAnalytics;
  }
});
