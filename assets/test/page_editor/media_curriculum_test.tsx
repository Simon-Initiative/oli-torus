import React, { useState } from 'react';
import { Provider } from 'react-redux';
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { Maybe } from 'tsmonad';
import { CurriculumMediaModal, MediaPickerFooter } from 'components/media/MediaPickerFooter';
import { OrderedMediaLibrary } from 'components/media/OrderedMediaLibrary';
import { UrlOrUpload } from 'components/media/UrlOrUpload';
import {
  MIMETYPE_FILTERS,
  MediaManager,
  SELECTION_TYPES,
} from 'components/media/manager/MediaManager';
import {
  createMedia,
  deleteMedia,
  fetchMedia,
  fetchMediaCurriculum,
  fetchMediaCurriculumItems,
} from 'data/persistence/media';
import { configureStore } from 'state/store';
import { MediaItem } from 'types/media';

jest.mock('data/persistence/media');

const fetchCurriculum = jest.mocked(fetchMediaCurriculum);
const fetchItems = jest.mocked(fetchMediaCurriculumItems);
const loadUnscoped = jest.fn().mockResolvedValue(Maybe.nothing());
const clearSelection = jest.fn();

function media(fileName: string, mimeType: string): MediaItem {
  return {
    guid: fileName,
    fileName,
    mimeType,
    url: `https://example.org/${fileName}`,
    dateCreated: '2026-01-01T00:00:00Z',
    dateUpdated: '2026-01-01T00:00:00Z',
    fileSize: 100,
    rev: 1,
  };
}

function deferredItems() {
  let resolve!: (items: MediaItem[]) => void;
  let reject!: () => void;
  const promise = new Promise<MediaItem[]>((success, failure) => {
    resolve = success;
    reject = () => failure(new Error('Network error'));
  });
  return { promise, resolve, reject };
}

function mountPicker() {
  return render(
    <MediaPickerFooter clearSelection={clearSelection}>
      {(footer) => (
        <>
          <MediaManager
            media={new OrderedMediaLibrary()}
            projectSlug="project"
            mimeFilter={MIMETYPE_FILTERS.IMAGE}
            selectionType={SELECTION_TYPES.SINGLE}
            onLoadCourseMediaNextPage={loadUnscoped}
            onLoadMediaItemByPath={jest.fn()}
            onResetMedia={jest.fn()}
            onSelectionChange={jest.fn()}
          />
          <footer>{footer}</footer>
        </>
      )}
    </MediaPickerFooter>,
  );
}

async function getFilter() {
  const filter = within(screen.getByRole('contentinfo')).getByRole('combobox', {
    name: 'Curriculum',
  });
  await waitFor(() => expect(filter).toBeEnabled());
  return filter;
}

beforeEach(() => {
  jest.resetAllMocks();
  loadUnscoped.mockResolvedValue(Maybe.nothing());
  window.localStorage.removeItem('media-manager-layout');
  fetchCurriculum.mockResolvedValue([
    { id: 1, level: 1, label: 'Topic 1 · Basics' },
    { id: 2, level: 2, label: 'Module 1 · Novice' },
    { id: 3, level: 1, label: 'Topic 2 · Advanced' },
  ]);
});

test('loads the first and latest scope and filters all returned file types locally', async () => {
  const first = deferredItems();
  const latest = deferredItems();
  fetchItems.mockReturnValueOnce(first.promise).mockReturnValueOnce(latest.promise);
  mountPicker();
  const filter = await getFilter();
  expect(filter).toHaveValue('');
  expect(screen.getByRole('option', { name: 'Module 1 · Novice' })).toBeInTheDocument();
  expect(fetchItems).not.toHaveBeenCalled();

  fireEvent.change(filter, { target: { value: '1' } });
  fireEvent.change(filter, { target: { value: '2' } });
  fireEvent.change(filter, { target: { value: '3' } });
  expect(filter).toHaveValue('3');
  expect(screen.getByRole('status')).toHaveTextContent('Finding media');
  expect(fetchItems.mock.calls).toEqual([['project', 1]]);
  expect(clearSelection).toHaveBeenCalled();

  await act(async () => first.resolve([media('stale.png', 'image/png')]));
  expect(fetchItems.mock.calls).toEqual([
    ['project', 1],
    ['project', 3],
  ]);
  expect(screen.queryByText('stale.png')).not.toBeInTheDocument();
  expect(screen.getByRole('status')).toHaveTextContent('Finding media');

  await act(async () =>
    latest.resolve([media('current.png', 'image/png'), media('current.mp4', 'video/mp4')]),
  );
  expect(screen.getByText('current.png')).toBeInTheDocument();
  expect(screen.queryByText('current.mp4')).not.toBeInTheDocument();
  fireEvent.click(screen.getByText('Video', { exact: true }));
  expect(screen.getByText('current.mp4')).toBeInTheDocument();
  expect(screen.queryByText('current.png')).not.toBeInTheDocument();
  fireEvent.click(screen.getByText('All Media', { exact: true }));
  expect(screen.getByText('current.png')).toBeInTheDocument();
  expect(screen.getByText('current.mp4')).toBeInTheDocument();
  expect(fetchItems).toHaveBeenCalledTimes(2);
  expect(loadUnscoped).toHaveBeenCalledTimes(1);
});

test('returns to all items during a request, retries failures, and resets on reopen', async () => {
  const first = deferredItems();
  fetchItems.mockReturnValueOnce(first.promise).mockRejectedValueOnce(new Error('Network error'));
  fetchItems.mockResolvedValueOnce([]);
  const picker = mountPicker();
  const filter = await getFilter();
  fireEvent.change(filter, { target: { value: '1' } });
  fireEvent.change(filter, { target: { value: '2' } });
  fireEvent.change(filter, { target: { value: '' } });
  expect(screen.queryByText(/Finding media/)).not.toBeInTheDocument();
  expect(loadUnscoped).toHaveBeenCalledTimes(2);
  await act(async () => first.reject());
  expect(fetchItems).toHaveBeenCalledTimes(1);
  expect(screen.queryByRole('alert')).not.toBeInTheDocument();

  fireEvent.change(filter, { target: { value: '3' } });
  expect(await screen.findByRole('alert')).toHaveTextContent('Could not load media');
  fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
  expect(await screen.findByRole('status')).toHaveTextContent('No matching media');
  expect(fetchItems).toHaveBeenCalledTimes(3);

  picker.unmount();
  mountPicker();
  expect(await getFilter()).toHaveValue('');
  expect(fetchItems).toHaveBeenCalledTimes(3);
});

function ImagePicker() {
  const [selected, setSelected] = useState('');
  return (
    <CurriculumMediaModal
      title="Select Image"
      okLabel="Select"
      disableOk={!selected}
      clearMediaSelection={() => setSelected('')}
    >
      <UrlOrUpload
        projectSlug="project"
        mimeFilter={MIMETYPE_FILTERS.IMAGE}
        selectionType={SELECTION_TYPES.SINGLE}
        onUrlChange={setSelected}
        onMediaSelectionChange={(items) => setSelected(items[0]?.url ?? '')}
      />
    </CurriculumMediaModal>
  );
}

describe('page editor media modal', () => {
  const originalJQuery = window.$;
  beforeEach(() => {
    // jsdom does not animate Bootstrap modals.
    window.$ = jest.fn(() => ({ modal: jest.fn(), on: jest.fn() })) as unknown as JQueryStatic;
    jest.mocked(fetchMedia).mockResolvedValue({
      type: 'success',
      offset: 0,
      limit: 60,
      order: 'desc',
      orderBy: 'dateCreated',
      numResults: 0,
      totalResults: 0,
      results: [],
    });
  });

  afterEach(() => {
    cleanup();
    window.$ = originalJQuery;
  });

  async function openModal() {
    const store = configureStore();
    const picker = render(
      <Provider store={store}>
        <ImagePicker />
      </Provider>,
    );
    const filter = screen.getByRole('combobox', { name: 'Curriculum' });
    await waitFor(() => expect(filter).toBeEnabled());
    return { filter, picker };
  }

  test('supports keyboard selection in list view and clears confirmation on a scope change', async () => {
    fetchItems.mockResolvedValueOnce([media('first.png', 'image/png')]).mockResolvedValueOnce([]);
    const { filter } = await openModal();
    const confirm = screen.getByRole('button', { name: 'Select', exact: true });
    expect(confirm).toBeDisabled();

    fireEvent.change(filter, { target: { value: '1' } });
    fireEvent.click(screen.getByRole('button', { name: 'List' }));
    const row = await screen.findByRole('button', { name: 'first.png' });
    fireEvent.keyDown(row, { key: 'Enter' });
    expect(row).toHaveAttribute('aria-pressed', 'true');
    expect(confirm).toBeEnabled();

    fireEvent.click(screen.getByRole('button', { name: 'Video' }));
    expect(screen.queryByRole('button', { name: 'first.png' })).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'first.png' })).toBeInTheDocument();
    fireEvent.change(filter, { target: { value: '2' } });
    expect(confirm).toBeDisabled();
    expect(screen.queryByRole('link', { name: 'first.png' })).not.toBeInTheDocument();
    expect(await screen.findByText('No matching media in this container.')).toBeInTheDocument();
  });

  test('archives within the scope and returns to All items to select a new upload', async () => {
    const used = media('used.png', 'image/png');
    const uploaded = media('upload.png', 'image/png');
    fetchItems.mockResolvedValue([used]);
    jest.mocked(deleteMedia).mockResolvedValue({ type: 'success', count: 1 });
    jest.mocked(createMedia).mockResolvedValue({ title: 'success', url: uploaded.url });

    const { filter, picker } = await openModal();
    fireEvent.change(filter, { target: { value: '1' } });
    fireEvent.click(await screen.findByRole('button', { name: used.fileName }));
    fireEvent.click(screen.getByTitle('Archive Media'));
    fireEvent.click(await screen.findByRole('button', { name: 'Delete Media' }));
    expect(await screen.findByText('No matching media in this container.')).toBeInTheDocument();
    expect(filter).toHaveValue('1');
    expect(deleteMedia).toHaveBeenCalledWith('project', [used.guid]);

    jest.mocked(fetchMedia).mockResolvedValue({
      type: 'success',
      offset: 0,
      limit: 60,
      order: 'desc',
      orderBy: 'dateCreated',
      numResults: 1,
      totalResults: 1,
      results: [uploaded],
    });
    const input = picker.container.querySelector('input[type=file]') as HTMLInputElement;
    fireEvent.change(input, { target: { files: [new File(['image'], uploaded.fileName)] } });
    await waitFor(() => expect(filter).toHaveValue(''));
    expect(await screen.findByRole('link', { name: uploaded.fileName })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Select', exact: true })).toBeEnabled();
    expect(fetchItems).toHaveBeenCalledTimes(1);
  });
});
