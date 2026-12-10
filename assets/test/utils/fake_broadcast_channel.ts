/**
 * In-memory BroadcastChannel for jsdom, which does not provide one. Like the browser API,
 * a message reaches every other open channel with the same name, never the sender.
 */
export class FakeBroadcastChannel {
  static channels: FakeBroadcastChannel[] = [];

  onmessage: ((event: MessageEvent<unknown>) => void) | null = null;
  readonly sent: unknown[] = [];

  constructor(readonly name: string) {
    FakeBroadcastChannel.channels.push(this);
  }

  postMessage(data: unknown) {
    this.sent.push(data);
    FakeBroadcastChannel.channels
      .filter((channel) => channel !== this && channel.name === this.name)
      .forEach((channel) => channel.onmessage?.(new MessageEvent('message', { data })));
  }

  close() {
    FakeBroadcastChannel.channels = FakeBroadcastChannel.channels.filter((c) => c !== this);
  }

  static install() {
    FakeBroadcastChannel.channels = [];
    (globalThis as { BroadcastChannel?: unknown }).BroadcastChannel = FakeBroadcastChannel;
  }

  static uninstall() {
    FakeBroadcastChannel.channels = [];
    delete (globalThis as { BroadcastChannel?: unknown }).BroadcastChannel;
  }
}
