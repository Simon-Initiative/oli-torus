import React, { useEffect } from 'react';
import { Dropdown } from 'react-bootstrap';
import { createPortal } from 'react-dom';
import { createSelector } from '@reduxjs/toolkit';
import * as Immutable from 'immutable';
import { Maybe } from 'tsmonad';
import { formatDate } from 'components/activities/common/utils';
import { LoadingSpinner, LoadingSpinnerSize } from 'components/common/LoadingSpinner';
import ConfirmDelete from 'apps/authoring/components/Modal/DeleteConfirmationModal';
import {
  MediaCurriculumContainer,
  fetchMediaCurriculum,
  fetchMediaCurriculumItems,
} from 'data/persistence/media';
import { MediaItem } from 'types/media';
import { classNames } from 'utils/classNames';
import { relativeToNow } from 'utils/date';
import { convert, stringFormat } from 'utils/format';
import guid from 'utils/guid';
import { MediaCurriculumFilter, MediaPickerFooterContext } from '../MediaPickerFooter';
import { OrderedMediaLibrary } from '../OrderedMediaLibrary';
import { MediaIcon } from './MediaIcon';
import './MediaManager.scss';
import { VideoUploadWarning } from './VideoUploadWarning';
import { deleteFiles } from './delete';
import { uploadFiles } from './upload';

const PAGELOAD_TRIGGER_MARGIN_PX = 100;
const SCOPED_PAGE_SIZE = 60;
const MAX_NAME_LENGTH = 30;
const PAGE_LOADING_MESSAGE = 'Hang on while we load your items...';

export const MIMETYPE_FILTERS = {
  IMAGE: ['image/jpeg', 'image/png', 'image/tiff', 'image/gif'],
  AUDIO: ['audio/mpeg', 'audio/wav', 'audio/mid', 'audio/mp4'],
  VIDEO: ['video/mp4', 'video/mpeg', 'video/webm', 'video/ogg', 'video/quicktime'],
  HTML: ['text/html'],
  CSV: ['text/csv'],
  CAPTIONS: ['text/vtt'],
  ALL: undefined,
};

export enum SELECTION_TYPES {
  MULTI,
  SINGLE,
  NONE,
}

export enum LAYOUTS {
  GRID,
  LIST,
}

const SORT_MAPPINGS = {
  Newest: {
    orderBy: 'dateCreated',
    order: 'desc',
    icon: 'fa fa-calendar',
  },
  Oldest: {
    orderBy: 'dateCreated',
    order: 'asc',
    icon: 'fa fa-calendar',
  },
  'A-Z': {
    orderBy: 'fileName',
    order: 'asc',
    icon: 'fas fa-sort-alpha-up',
  },
  'Z-A': {
    orderBy: 'fileName',
    order: 'desc',
    icon: 'fas fa-sort-alpha-down',
  },
  Type: {
    orderBy: 'mimeType',
    order: 'asc',
    icon: 'far fa-file-image',
  },
  'File Size': {
    orderBy: 'fileSize',
    order: 'asc',
    icon: 'fas fa-sort-numeric-up',
  },
} as any;

const getSortMappingKey = (orderBy: string, order?: string) => {
  return Object.keys(SORT_MAPPINGS).find(
    (key) =>
      orderBy === SORT_MAPPINGS[key].orderBy &&
      (order === undefined || order === SORT_MAPPINGS[key].order),
  );
};

const popOpenImage = (e: any) => {
  const link = e.target;
  const w = window.open(
    link.href,
    link.target || '_blank',
    'menubar=no,toolbar=no,location=no,directories=no,status=no,scrollbars=no,' +
      'resizable=no,dependent,width=800,height=620',
  );

  // allow the link to work if popup is blocked
  return w ? false : true;
};

export interface MediaManagerProps {
  disabled?: boolean;
  className?: string;
  projectSlug: string;
  media: OrderedMediaLibrary;
  mimeFilter?: string[] | undefined;
  selectionType: SELECTION_TYPES;
  initialSelectionPaths?: string[];
  onLoadCourseMediaNextPage: (
    projectSlug: string,
    mimeFilter: string[] | undefined,
    searchText: string,
    orderBy: string,
    order: string,
  ) => Promise<Maybe<Immutable.List<MediaItem>>>;
  onResetMedia: () => void;
  onSelectionChange: (selection: MediaItem[]) => void;
  onLoadMediaItemByPath: (projectSlug: string, path: string) => Promise<Maybe<MediaItem>>;
  onNotFound?: () => void; // Emitted when the initial media item set is not found. Can be useful for selecting default tab on UrlOrUpload
  showCurriculum?: boolean;
}

export interface MediaManagerState {
  selection: Immutable.List<string>;
  searchText: string;
  orderBy: string;
  order: string;
  layout: LAYOUTS;
  showDetails: boolean;
  error: Maybe<string>;
  filteredMimeTypes: string[] | undefined;
  uploading: boolean;
  duplicateWarning: string[];
  showConfirmDelete: boolean;
  containers: MediaCurriculumContainer[];
  containerOptionsStatus: 'loading' | 'ready' | 'error';
  selectedContainer: number | null;
  scopedItems: MediaItem[] | null;
  scopedError: boolean;
  scopedLimit: number;
}

const setMediaManagerLayoutSetting = (layout: LAYOUTS) => {
  window.localStorage.setItem('media-manager-layout', layout === LAYOUTS.LIST ? 'list' : 'grid');
};

const getMediaManagerLayoutSetting = (): LAYOUTS => {
  const layout = window.localStorage.getItem('media-manager-layout');
  switch (layout) {
    case 'list':
      return LAYOUTS.LIST;
    case 'grid':
    default:
      return LAYOUTS.GRID;
  }
};

/**
 * MediaManager React Component
 */
export class MediaManager extends React.PureComponent<MediaManagerProps, MediaManagerState> {
  static contextType = MediaPickerFooterContext;
  declare context: React.ContextType<typeof MediaPickerFooterContext>;

  scrollView: HTMLElement;
  scrollContent: HTMLElement;
  private curriculumInFlight = false;
  private curriculumChanged = false;
  private mounted = false;
  private archivedIds = new Set<string>();

  constructor(props: MediaManagerProps) {
    super(props);

    this.state = {
      selection: Immutable.List<string>(),
      searchText: '',
      orderBy: SORT_MAPPINGS.Newest.orderBy,
      order: SORT_MAPPINGS.Newest.order,
      layout: getMediaManagerLayoutSetting(),
      showDetails: true,
      error: Maybe.nothing<string>(),
      filteredMimeTypes: props.mimeFilter,
      uploading: false,
      duplicateWarning: [],
      showConfirmDelete: false,
      containers: [],
      containerOptionsStatus: 'loading',
      selectedContainer: null,
      scopedItems: null,
      scopedError: false,
      scopedLimit: SCOPED_PAGE_SIZE,
    };

    this.onScroll = this.onScroll.bind(this);
    this.isSelected = this.isSelected.bind(this);
    this.onSelect = this.onSelect.bind(this);
    this.onSearch = this.onSearch.bind(this);
    this.onChangeLayout = this.onChangeLayout.bind(this);
  }

  componentDidMount() {
    this.mounted = true;
    if (this.context) this.loadContainerOptions();

    const { initialSelectionPaths, onLoadMediaItemByPath } = this.props;
    this.reloadUnscopedMedia();

    // load initial selection data
    if (initialSelectionPaths) {
      Promise.all(
        initialSelectionPaths
          .filter((path) => path)
          .map((path) => onLoadMediaItemByPath(this.props.projectSlug, path.replace(/^[./]+/, ''))),
      )
        .then((mediaItems) => {
          if (!this.mounted || this.curriculumChanged) return;

          if (mediaItems.length === 1 && Maybe.isNothing(mediaItems[0])) {
            // Had a single initial entry and it was not found so an upstream component can decide what to do, such as display a text input instead.
            this.props.onNotFound && this.props.onNotFound();
          }

          this.setState({
            selection: Immutable.List(
              mediaItems
                .map(
                  (mi) =>
                    mi.caseOf({
                      just: (item) => item.guid,
                      nothing: () => undefined,
                    }) as string,
                )
                .filter((i) => i),
            ),
            error: Maybe.nothing<string>(),
          });
        })
        .catch((e) => {
          if (this.mounted && !this.curriculumChanged) {
            this.setState({ error: Maybe.just(e.message) });
          }
        });
    }
  }

  componentWillUnmount() {
    this.mounted = false;
    const { onResetMedia } = this.props;

    this.scrollView?.removeEventListener('scroll', this.onScroll);
    onResetMedia();
  }

  private loadContainerOptions = async () => {
    this.setState({ containerOptionsStatus: 'loading' });
    try {
      const containers = await fetchMediaCurriculum(this.props.projectSlug);
      if (this.mounted) this.setState({ containers, containerOptionsStatus: 'ready' });
    } catch {
      if (this.mounted) this.setState({ containerOptionsStatus: 'error' });
    }
  };

  private selectContainer = (selectedContainer: number | null) => {
    if (this.state.selectedContainer === selectedContainer) return;

    this.curriculumChanged = true;
    this.context?.clearSelection?.();
    this.setState(
      {
        selectedContainer,
        scopedItems: null,
        scopedError: false,
        scopedLimit: SCOPED_PAGE_SIZE,
        selection: Immutable.List<string>(),
      },
      () => {
        if (this.state.selectedContainer === null) {
          this.refreshUnscopedMedia();
        } else {
          this.loadScopedItems();
        }
      },
    );
  };

  private loadScopedItems = async () => {
    const container = this.state.selectedContainer;
    if (this.curriculumInFlight || container === null) return;

    this.curriculumInFlight = true;
    this.setState({ scopedError: false });
    try {
      const scopedItems = await fetchMediaCurriculumItems(this.props.projectSlug, container);
      if (this.mounted && this.state.selectedContainer === container) {
        this.setState({
          scopedItems: scopedItems.filter((item) => !this.archivedIds.has(item.guid)),
        });
      }
    } catch {
      if (this.mounted && this.state.selectedContainer === container) {
        this.setState({ scopedError: true });
      }
    } finally {
      this.curriculumInFlight = false;
      if (this.mounted && this.state.selectedContainer !== container) this.loadScopedItems();
    }
  };

  private reloadUnscopedMedia() {
    const { searchText, orderBy, order, filteredMimeTypes } = this.state;
    return this.props.onLoadCourseMediaNextPage(
      this.props.projectSlug,
      filteredMimeTypes,
      searchText,
      orderBy,
      order,
    );
  }

  private refreshUnscopedMedia() {
    this.props.onResetMedia();
    return this.reloadUnscopedMedia();
  }

  private filteredScopedItems = createSelector(
    (state: MediaManagerState) => state.scopedItems,
    (state: MediaManagerState) => state.filteredMimeTypes,
    (state: MediaManagerState) => state.searchText,
    (state: MediaManagerState) => state.orderBy,
    (state: MediaManagerState) => state.order,
    (scopedItems, filteredMimeTypes, searchText, orderBy, order) => {
      const search = searchText.toLowerCase();
      const items = (scopedItems ?? []).filter(
        (item) =>
          (!filteredMimeTypes || filteredMimeTypes.includes(item.mimeType)) &&
          item.fileName.toLowerCase().includes(search),
      );
      const sortField = orderBy as 'dateCreated' | 'fileName' | 'mimeType' | 'fileSize';
      const direction = order === 'asc' ? 1 : -1;

      return items.sort((left, right) => {
        const comparison =
          sortField === 'fileSize'
            ? left.fileSize - right.fileSize
            : left[sortField].localeCompare(right[sortField]);
        return direction * comparison || left.guid.localeCompare(right.guid);
      });
    },
  );

  private scopedItemsById = createSelector(
    (state: MediaManagerState) => state.scopedItems,
    (items) => new Map(items?.map((item) => [item.guid, item])),
  );

  private displayedMedia() {
    if (this.state.selectedContainer === null) return this.props.media;

    const items = this.filteredScopedItems(this.state);
    return new OrderedMediaLibrary({ references: this.props.media.references }).load(
      Immutable.List(items.slice(0, this.state.scopedLimit)),
      items.length,
    );
  }

  private findMediaItem = (id: string) =>
    this.state.selectedContainer === null
      ? this.props.media.getItem(id)
      : this.scopedItemsById(this.state).get(id);

  onUploadClick(id: string) {
    (window as any).$('#' + id).trigger('click');
  }

  onDelete() {
    const { selection } = this.state;

    deleteFiles(this.props.projectSlug, selection.toArray())
      .then(() => {
        if (!this.mounted) return;

        selection.forEach((id) => this.archivedIds.add(id));
        this.setState(
          ({ selection: currentSelection, scopedItems }) => ({
            selection: currentSelection.filter((id) => !selection.includes(id)),
            scopedItems: scopedItems?.filter((item) => !this.archivedIds.has(item.guid)) ?? null,
          }),
          () => {
            if (this.state.selectedContainer === null) this.refreshUnscopedMedia();
            if (this.state.selection.isEmpty()) this.context?.clearSelection?.();
          },
        );
      })
      .catch((e: Error | string) => {
        if (typeof e === 'string') {
          this.setState({ error: Maybe.just(e) });
        } else {
          this.setState({ error: Maybe.just(e.message) });
        }
      });
  }

  setShowConfirmDelete(showConfirmDelete: boolean) {
    this.setState({ showConfirmDelete });
  }

  setupScrollListener(scrollView: HTMLElement) {
    this.scrollView?.removeEventListener('scroll', this.onScroll);
    this.scrollView = scrollView;
    this.scrollView?.addEventListener('scroll', this.onScroll);
  }

  onScroll() {
    if (
      this.scrollContent &&
      this.scrollView.scrollTop + PAGELOAD_TRIGGER_MARGIN_PX >
        this.scrollContent.offsetHeight - this.scrollView.offsetHeight
    ) {
      if (this.state.selectedContainer === null) {
        const { media } = this.props;
        if (!media.isLoading && !media.allItemsLoaded()) this.reloadUnscopedMedia();
      } else if (this.state.scopedLimit < this.filteredScopedItems(this.state).length) {
        this.setState(({ scopedLimit }) => ({ scopedLimit: scopedLimit + SCOPED_PAGE_SIZE }));
      }
    }
  }

  onFileUpload(files: FileList) {
    // get a list of the files to upload
    const fileList: File[] = [];
    for (let i = 0; i < files.length; i = i + 1) {
      fileList.push(files[i]);
    }

    this.setState({ uploading: true });
    // sequentially upload files one at a time, then reload the media page
    uploadFiles(this.props.projectSlug, fileList)
      .then((result: any) => {
        if (!this.mounted) return;

        const duplicates = result.filter((r: any) => r.duplicate).map((r: any) => r.filename);
        if (duplicates.length > 0) {
          this.setState({ duplicateWarning: duplicates });
        }

        const reloadAndSelect = async () => {
          const items = await this.refreshUnscopedMedia();
          const url = result[0]?.url;
          if (!this.mounted || this.state.selectedContainer !== null || !url) return;

          const uploaded = items.caseOf({
            just: (items) => items.find((item) => item.url === url),
            nothing: () => undefined,
          });
          const selectUploaded = (item: MediaItem) => {
            if (this.isItemSelectable(this.props.selectionType, item)) {
              this.onSelect(item.guid, item);
            }
          };
          if (uploaded) {
            selectUploaded(uploaded);
          } else {
            const media = await this.props.onLoadMediaItemByPath(this.props.projectSlug, url);
            if (!this.mounted || this.state.selectedContainer !== null) return;
            media.lift(selectUploaded);
          }
          this.setState({ error: Maybe.nothing<string>() });
        };

        if (this.state.selectedContainer === null) {
          return reloadAndSelect();
        }
        this.context?.clearSelection?.();
        return new Promise<void>((resolve, reject) => {
          this.setState(
            {
              selectedContainer: null,
              scopedItems: null,
              scopedError: false,
              selection: Immutable.List<string>(),
            },
            () => reloadAndSelect().then(resolve, reject),
          );
        });
      })
      .catch((e: Error | string) => {
        if (typeof e === 'string') {
          this.setState({ error: Maybe.just(e) });
        } else {
          this.setState({ error: Maybe.just(e.message) });
        }
      })
      .finally(() => {
        if (this.mounted) this.setState({ uploading: false });
      });
  }

  onChangeLayout(newLayout: LAYOUTS) {
    setMediaManagerLayoutSetting(newLayout);
    this.setState({
      layout: newLayout,
    });
  }

  isSelected(guid: string) {
    const { selection } = this.state;

    return selection.includes(guid);
  }

  onSelect(guid: string, selectedItem?: MediaItem) {
    const { selectionType, onSelectionChange } = this.props;
    const { selection } = this.state;

    let updatedSelection = selection;

    if (selectionType === SELECTION_TYPES.SINGLE) {
      // clear the current selection
      updatedSelection = Immutable.List([guid]);
    } else if (selectionType === SELECTION_TYPES.MULTI) {
      if (this.isSelected(guid)) {
        // unselect item
        updatedSelection = updatedSelection.remove(updatedSelection.findIndex((s) => s === guid));
      } else {
        // select item
        updatedSelection = updatedSelection.push(guid);
      }
    } else {
      return;
    }

    this.setState({
      selection: updatedSelection,
    });

    onSelectionChange(
      updatedSelection
        .map((id) => (selectedItem?.guid === id ? selectedItem : this.findMediaItem(id)))
        .filter((item): item is MediaItem => item !== undefined)
        .toArray(),
    );
  }

  onSearch(searchText: string) {
    this.setState({ searchText, scopedLimit: SCOPED_PAGE_SIZE }, this.updateDisplayedMedia);
  }

  onSortChange(sortKey: string) {
    this.setState(
      {
        orderBy: SORT_MAPPINGS[sortKey].orderBy,
        order: SORT_MAPPINGS[sortKey].order,
        scopedLimit: SCOPED_PAGE_SIZE,
      },
      this.updateDisplayedMedia,
    );
  }

  private updateDisplayedMedia = () => {
    if (this.scrollView) this.scrollView.scrollTop = 0;
    if (this.state.selectedContainer === null) this.refreshUnscopedMedia();
  };

  isItemSelectable = (selectionType: SELECTION_TYPES, item: MediaItem) => {
    // pre-MER-5091 .vtt files got MIME-type octet-stream
    const isLegacyVtt = (item: MediaItem) =>
      item.mimeType === 'application/octet-stream' && item.fileName.toLowerCase().endsWith('.vtt');

    return (
      selectionType !== SELECTION_TYPES.NONE &&
      (!this.props.mimeFilter ||
        this.props.mimeFilter.includes(item.mimeType) ||
        (this.props.mimeFilter.includes('text/vtt') && isLegacyVtt(item)))
    );
  };

  private mediaItemInteraction(
    item: MediaItem,
    disabled: boolean,
  ): React.HTMLAttributes<HTMLDivElement> {
    if (disabled || !this.isItemSelectable(this.props.selectionType, item)) return {};

    return {
      role: 'button',
      tabIndex: 0,
      'aria-label': item.fileName,
      'aria-pressed': this.isSelected(item.guid),
      onClick: () => this.onSelect(item.guid),
      onKeyDown: (event) => {
        if ((event.key === 'Enter' || event.key === ' ') && !event.repeat) {
          event.preventDefault();
          this.onSelect(item.guid);
        }
      },
    };
  }

  renderMediaList(disabled: boolean, media: OrderedMediaLibrary) {
    const { selectionType } = this.props;

    const isLoadingMedia = media.isLoading;

    const allItemsLoaded = media.allItemsLoaded();

    const mediaItems: MediaItem[] = media.getItems() as MediaItem[];

    const mediaItemRefs = media.references;

    return (
      <div className="media-list">
        <div className="list-header">
          <div className="sel-col" />
          <div className="name-col">Name</div>
          <div className="refs-col">References</div>
          <div className="date-col">Date Modified</div>
          <div className="size-col">Size</div>
        </div>
        <div className="list-body" ref={(el) => this.setupScrollListener(el as HTMLElement)}>
          <div ref={(el) => (this.scrollContent = el as HTMLElement)}>
            {mediaItems.map((item) => (
              <div
                key={item.guid}
                className={
                  `media-item ${this.isSelected(item.guid) ? 'selected' : ''} ` +
                  `${
                    this.isItemSelectable(selectionType, item) && !disabled
                      ? 'selectable'
                      : 'not-selectable'
                  }`
                }
                {...this.mediaItemInteraction(item, disabled)}
              >
                <div className="sel-col">
                  <input
                    type="checkbox"
                    readOnly
                    className="selection-check"
                    checked={this.isSelected(item.guid)}
                    tabIndex={-1}
                    aria-hidden="true"
                  />
                </div>
                <div className="name-col">
                  <MediaIcon filename={item.fileName} mimeType={item.mimeType} url={item.url} />
                  {` ${item.fileName}`}
                </div>
                <div className="refs-col">
                  {mediaItemRefs.get(item.guid) && (mediaItemRefs.get(item.guid) as any).size}
                </div>
                <div className="date-col">{formatDate(item.dateUpdated)}</div>
                <div className="size-col">{convert.toByteNotation(item.fileSize)}</div>
              </div>
            ))}
            {isLoadingMedia && !allItemsLoaded ? (
              <LoadingSpinner key="loading" size={LoadingSpinnerSize.Small} className="p-3">
                {PAGE_LOADING_MESSAGE}
              </LoadingSpinner>
            ) : null}
          </div>
        </div>
      </div>
    );
  }

  renderMediaGrid(disabled: boolean, media: OrderedMediaLibrary) {
    const { selectionType } = this.props;

    const isLoadingMedia = media.isLoading;

    const allItemsLoaded = media.allItemsLoaded();

    const mediaItems: MediaItem[] = media.getItems() as MediaItem[];

    return (
      <div className="media-grid" ref={(el) => this.setupScrollListener(el as HTMLElement)}>
        <div className="scroll-content" ref={(el) => (this.scrollContent = el as HTMLElement)}>
          {mediaItems.map((item) => (
            <div
              key={item.guid}
              className={
                `media-item ${this.isSelected(item.guid) ? 'selected' : ''} ` +
                `${
                  this.isItemSelectable(selectionType, item) && !disabled
                    ? 'selectable'
                    : 'not-selectable'
                }`
              }
              {...this.mediaItemInteraction(item, disabled)}
            >
              <input
                type="checkbox"
                readOnly
                className="selection-check"
                checked={this.isSelected(item.guid)}
                tabIndex={-1}
                aria-hidden="true"
              />
              <MediaIcon filename={item.fileName} mimeType={item.mimeType} url={item.url} />
              <div className="name">
                {stringFormat.ellipsize(item.fileName, MAX_NAME_LENGTH, 12)}
              </div>
            </div>
          ))}
        </div>
        {isLoadingMedia && !allItemsLoaded ? (
          <LoadingSpinner key="loading" size={LoadingSpinnerSize.Small} className="p-3">
            {PAGE_LOADING_MESSAGE}
          </LoadingSpinner>
        ) : null}
      </div>
    );
  }

  renderMediaSelectionDetails(disabled: boolean) {
    const { selection, showDetails, showConfirmDelete } = this.state;

    const selectedMediaItems = selection
      .map(this.findMediaItem)
      .filter((item) => !!item) as Immutable.List<MediaItem>;

    if (selectedMediaItems.size > 1) {
      return (
        <div className="flex">
          <div className="media-selection-details flex-grow-1">
            <div className="details-title">Multiple Items Selected</div>
          </div>
          <div>
            <button
              className="btn p-0 ml-1"
              onClick={() => this.setShowConfirmDelete(true)}
              title="Archive Media"
            >
              <i className="fa fa-trash" />
            </button>
          </div>
        </div>
      );
    }

    const _detailsOnClick = () => this.setState({ showDetails: !showDetails });

    if (selectedMediaItems.size > 0) {
      const selectedItem = selectedMediaItems.first() as MediaItem;

      return (
        <div className="flex">
          <div className="media-selection-details flex-grow-1">
            <div className="details-title">
              <span>
                Selected:{' '}
                <a
                  href={selectedItem.url}
                  rel="noreferrer"
                  target="_blank"
                  onClick={(e) => {
                    if (!disabled) {
                      popOpenImage(e);
                    }
                  }}
                >
                  {stringFormat.ellipsize(selectedItem.fileName, 65, 5)}
                </a>
              </span>
              {showDetails ? (
                <i className="fa-solid fa-angle-down"></i>
              ) : (
                <i className="fa-solid fa-angle-up"></i>
              )}
            </div>
            {showDetails && (
              <div className="details-content">
                <MediaIcon
                  filename={selectedItem.fileName}
                  mimeType={selectedItem.mimeType}
                  url={selectedItem.url}
                />
                <div className="details-info">
                  <div className="detail-row date-created">
                    <b>Uploaded:</b> {relativeToNow(new Date(selectedItem.dateCreated))}
                  </div>
                  <div className="detail-row file-size">
                    <b>Size:</b> {convert.toByteNotation(selectedItem.fileSize)}
                  </div>
                </div>
              </div>
            )}
            {showConfirmDelete && (
              <ConfirmDelete
                show={showConfirmDelete}
                title="Archive Media"
                elementType="Media"
                explanation="Are you sure you want to archive the file(s)? Note that archived media items are no longer available in the media library and the archiving process is not reversible"
                deleteHandler={() => {
                  this.onDelete();
                  this.setShowConfirmDelete(false);
                }}
                cancelHandler={() => {
                  this.setShowConfirmDelete(false);
                }}
              />
            )}
          </div>
          <div>
            <button
              className="btn p-0 ml-1"
              onClick={() => this.setShowConfirmDelete(true)}
              title="Archive Media"
            >
              <i className="fa fa-trash" />
            </button>
          </div>
        </div>
      );
    }
  }

  renderError() {
    const { error } = this.state;

    return error.caseOf({
      just: (error) => (
        <div className="alert alert-danger fade show" role="alert">
          Error: Could not upload file.
          <br />
          <i>{error}</i>
        </div>
      ),
      nothing: () => null,
    });
  }

  displayMediaOfType = (mimeFilter: string[] | undefined) => {
    this.setState(
      { filteredMimeTypes: mimeFilter, scopedLimit: SCOPED_PAGE_SIZE },
      this.updateDisplayedMedia,
    );
  };

  mimeTypeFilter = (type: string[] | undefined) => {
    const { filteredMimeTypes } = this.state;
    if (type === MIMETYPE_FILTERS.ALL || filteredMimeTypes === MIMETYPE_FILTERS.ALL) {
      return type === filteredMimeTypes ? 'active' : '';
    }

    return filteredMimeTypes.length === type.length &&
      filteredMimeTypes.every((mime, index) => mime === type[index])
      ? 'active'
      : '';
  };

  private renderMediaTypeFilter(label: string, types: string[] | undefined, disabled: boolean) {
    const active = this.mimeTypeFilter(types);
    return (
      <li className={active}>
        <button
          type="button"
          className="w-full"
          aria-pressed={active === 'active'}
          disabled={disabled}
          onClick={() => this.displayMediaOfType(types)}
        >
          {label}
        </button>
      </li>
    );
  }

  renderUploadingState = () => {
    const { uploading } = this.state;
    if (!uploading) {
      return null;
    }

    return (
      <div className="media-loading">
        <h1>Uploading File</h1>
      </div>
    );
  };

  private renderCurriculumFilter() {
    const target = this.context?.target;
    if (!target || this.props.showCurriculum === false) return null;

    return createPortal(
      <MediaCurriculumFilter
        containers={this.state.containers}
        loadState={this.state.containerOptionsStatus}
        selected={this.state.selectedContainer}
        onChange={this.selectContainer}
        retry={this.loadContainerOptions}
      />,
      target,
    );
  }

  private renderResults(disabled: boolean, media: OrderedMediaLibrary) {
    const { layout, selectedContainer, scopedItems, scopedError } = this.state;
    if (selectedContainer !== null) {
      if (scopedError) {
        return (
          <div role="alert" className="p-3">
            Could not load media for this container.{' '}
            <button type="button" className="underline" onClick={this.loadScopedItems}>
              Retry
            </button>
          </div>
        );
      }
      if (scopedItems === null) {
        return (
          <div role="status">
            <LoadingSpinner size={LoadingSpinnerSize.Small} className="p-3">
              Finding media in this container…
            </LoadingSpinner>
          </div>
        );
      }
    }

    const emptyScope = selectedContainer !== null && media.totalItems === 0;
    return (
      <>
        {emptyScope ? (
          <div className="p-3" role="status">
            No matching media in this container.
          </div>
        ) : layout === LAYOUTS.GRID ? (
          this.renderMediaGrid(disabled, media)
        ) : (
          this.renderMediaList(disabled, media)
        )}
        {this.renderMediaSelectionDetails(disabled)}
      </>
    );
  }

  render() {
    const { className, mimeFilter } = this.props;
    const { searchText, layout, orderBy, order } = this.state;
    const disabled = this.props.disabled === undefined ? false : this.props.disabled;
    const media = this.displayedMedia();

    const id = guid();

    const mediaCount = { numResults: media.totalItemsLoaded, totalResults: media.totalItems };

    return (
      <div className={`media-manager ${className || ''}`}>
        {this.renderCurriculumFilter()}
        {this.renderError()}
        {this.renderUploadingState()}
        {this.props.mimeFilter === MIMETYPE_FILTERS.VIDEO && <VideoUploadWarning />}
        <div className="media-toolbar">
          <input
            id={id}
            style={{ display: 'none' }}
            disabled={disabled}
            accept={mimeFilter && `${mimeFilter}`}
            multiple
            onChange={({ target: { files } }) => this.onFileUpload(files as FileList)}
            type="file"
          />
          <div className="media-toolbar-item">
            <button
              disabled={disabled}
              className="btn btn-primary media-toolbar-item upload"
              onClick={() => this.onUploadClick(id)}
            >
              <i className="fa fa-upload" /> Upload
            </button>
          </div>
          <div className="media-toolbar-item btn-group layout-control">
            <button
              disabled={disabled}
              className={`btn btn-outline-primary ${layout === LAYOUTS.GRID ? 'selected' : ''}`}
              onClick={() => this.onChangeLayout(LAYOUTS.GRID)}
            >
              <i className="fa fa-th" /> Grid
            </button>
            <button
              disabled={disabled}
              className={`btn btn-outline-primary ${layout === LAYOUTS.LIST ? 'selected' : ''}`}
              onClick={() => this.onChangeLayout(LAYOUTS.LIST)}
            >
              <i className="fa fa-th-list" /> List
            </button>
          </div>

          <div className="flex-grow-1"></div>

          <Dropdown className="media-toolbar-item sort-control dropdown">
            Sort by:&nbsp;
            <Dropdown.Toggle className="sort-btn" variant="none">
              <i
                className={classNames(
                  SORT_MAPPINGS[getSortMappingKey(orderBy, order) as any].icon,
                  'mr-2',
                )}
              />
              {` ${getSortMappingKey(orderBy, order)}`}
              <svg
                aria-hidden="true"
                focusable="false"
                data-prefix="fas"
                data-icon="caret-down"
                className="w-2 ml-2"
                role="img"
                xmlns="http://www.w3.org/2000/svg"
                viewBox="0 0 320 512"
              >
                <path
                  fill="currentColor"
                  d="M31.3 192h257.3c17.8 0 26.7 21.5 14.1 34.1L174.1 354.8c-7.8 7.8-20.5 7.8-28.3 0L17.2 226.1C4.6 213.5 13.5 192 31.3 192z"
                ></path>
              </svg>
            </Dropdown.Toggle>
            <Dropdown.Menu>
              {Object.keys(SORT_MAPPINGS).map((sortKey) => (
                <Dropdown.Item
                  disabled={disabled}
                  key={sortKey}
                  type="button"
                  className="dropdown-item"
                  onClick={() => this.onSortChange(sortKey)}
                >
                  {sortKey}
                </Dropdown.Item>
              ))}
            </Dropdown.Menu>
          </Dropdown>
          <div className="media-toolbar-item search">
            <div className="input-group">
              <input
                disabled={disabled}
                type="text"
                className="form-control"
                placeholder="Search"
                value={searchText}
                onChange={({ target: { value } }) => this.onSearch(value)}
              />
            </div>
          </div>
        </div>
        <div className="media-library">
          <ol className="media-sidebar text-center">
            {this.renderMediaTypeFilter('All Media', MIMETYPE_FILTERS.ALL, disabled)}
            {this.renderMediaTypeFilter('Images', MIMETYPE_FILTERS.IMAGE, disabled)}
            {this.renderMediaTypeFilter('Audio', MIMETYPE_FILTERS.AUDIO, disabled)}
            {this.renderMediaTypeFilter('Video', MIMETYPE_FILTERS.VIDEO, disabled)}
          </ol>
          <div className="media-content">{this.renderResults(disabled, media)}</div>
        </div>
        <div className="media-infobar">
          <div className="flex-spacer" />
          {(this.state.selectedContainer === null || this.state.scopedItems !== null) &&
            mediaCount.totalResults > -Infinity && (
              <div>
                Showing {mediaCount.numResults} of {mediaCount.totalResults}
              </div>
            )}
        </div>
        {
          // Show a toast for each duplicate file
          this.state.duplicateWarning.map((file, idx) => (
            <DuplicateToast
              key={idx}
              filename={file}
              onDismiss={() => this.setState({ duplicateWarning: [] })}
            />
          ))
        }
      </div>
    );
  }
}

export const DuplicateToast: React.FC<{ filename: string; onDismiss: () => void }> = ({
  filename,
  onDismiss,
}) => {
  useEffect(() => {
    const t = setTimeout(onDismiss, 5000);
    return () => clearTimeout(t);
  }, []);
  return (
    <div
      className="bg-body-50 text-body-800 w-64 fixed bottom-4 left-4 p-4 border-gray-800 border-1 rounded"
      onClick={onDismiss}
    >
      <strong className="me-auto">Duplicate File</strong>
      <p>{filename}</p>
      <p>This file was previously uploaded and has been selected for you.</p>
    </div>
  );
};
