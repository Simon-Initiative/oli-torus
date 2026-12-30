import { Socket } from 'phoenix';
import { watchDeadline } from '../../src/phoenix/deadline_channel';

type Receiver = { receive: jest.Mock };

const mockHandlers: Record<string, (payload: unknown) => void> = {};
const mockReplies: Record<string, () => void> = {};
const mockJoin: Receiver = {
  receive: jest.fn((status: string, callback: () => void) => {
    mockReplies[status] = callback;
    return mockJoin;
  }),
};
const mockChannel = {
  on: jest.fn((event: string, callback: (payload: unknown) => void) => {
    mockHandlers[event] = callback;
  }),
  join: jest.fn(() => mockJoin),
  leave: jest.fn(),
  onClose: jest.fn((callback: () => void) => {
    mockReplies['close'] = callback;
  }),
};
const mockSocket = {
  connect: jest.fn(),
  disconnect: jest.fn(),
  channel: jest.fn(() => mockChannel),
};

jest.mock('phoenix', () => ({ Socket: jest.fn(() => mockSocket) }));

describe('watchDeadline', () => {
  beforeEach(() => {
    jest.clearAllMocks();
    document.head.innerHTML = '<meta name="csrf-token" content="csrf-123">';
  });

  it('joins the attempt channel with the page CSRF token and reports pushed timing', () => {
    const onTiming = jest.fn();

    watchDeadline('attempt-1', onTiming);

    expect(Socket).toHaveBeenCalledWith('/v1/deadline', { params: { _csrf_token: 'csrf-123' } });
    expect(mockSocket.connect).toHaveBeenCalled();
    expect(mockSocket.channel).toHaveBeenCalledWith('deadline:attempt-1');
    expect(mockChannel.join).toHaveBeenCalled();

    const timing = { deadline: 1000, serverTime: 500, autoSubmit: true };
    mockHandlers['deadline_changed'](timing);
    expect(onTiming).toHaveBeenCalledWith(timing);
  });

  it('closes the socket when stopped', () => {
    const stop = watchDeadline('attempt-1', jest.fn());

    stop();

    expect(mockChannel.leave).toHaveBeenCalled();
    expect(mockSocket.disconnect).toHaveBeenCalled();
  });

  it('gives up instead of retrying when the server refuses the attempt', () => {
    watchDeadline('attempt-1', jest.fn());

    mockReplies['error']();

    expect(mockChannel.leave).toHaveBeenCalled();
    expect(mockSocket.disconnect).toHaveBeenCalled();
  });

  it('closes the socket when the server ends the channel', () => {
    watchDeadline('attempt-1', jest.fn());

    mockReplies['close']();

    expect(mockSocket.disconnect).toHaveBeenCalled();
  });

  it('does nothing on a page without a CSRF token', () => {
    document.head.innerHTML = '';

    watchDeadline('attempt-1', jest.fn())();

    expect(Socket).not.toHaveBeenCalled();
  });
});
