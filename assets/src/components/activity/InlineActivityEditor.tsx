import React from 'react';
import { TextEditor } from 'components/TextEditor';
import { ActivityModelSchema, Undoable } from 'components/activities/types';
import { Button, buttonClasses } from 'components/design_tokens/primitives/Button';
import { selectImage } from 'components/editing/elements/image/imageActions';
import { DeleteButton } from 'components/misc/DeleteButton';
import { ClockIcon, CopyIcon, TrashIcon } from 'components/misc/icons/Icons';
import { Tags } from 'components/resource/Tags';
import { ActivityLOs } from 'components/resource/objectives/ActivityLOs';
import { ActivityEditContext, ObjectiveMap } from 'data/content/activity';
import { Objective } from 'data/content/objective';
import { OptionalContentTypes } from 'data/content/resource';
import { Tag } from 'data/content/tags';
import { ResourceId } from 'data/types';
import { classNames } from 'utils/classNames';
import { valueOr } from 'utils/common';
import styles from './InlineActivityEditor.modules.scss';

const BANKED_ICON_BUTTON_CLASSES =
  'inline-flex size-6 items-center justify-center rounded-md text-Icon-icon-active transition hover:text-Icon-icon-hover disabled:cursor-not-allowed disabled:text-Text-text-low disabled:opacity-50 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary';

export interface ActivityEditorProps extends ActivityEditContext {
  editMode: boolean;
  supportsLtiConfiguration?: boolean;
  optionalContentTypes: OptionalContentTypes;
  projectSlug: string;
  revisionHistoryLink: boolean;
  allObjectives: Objective[];
  allTags: Tag[];
  banked: boolean;
  canRemove: boolean;
  contentBreaksExist: boolean;
  customToolbarItems?: React.ComponentType;
  onEdit: (state: EditorUpdate) => void;
  onPostUndoable: (undoable: Undoable) => void;
  onRegisterNewObjective: (o: Objective) => void;
  onRegisterNewTag: (o: Tag) => void;
  onRemove: () => void;
  onDuplicate?: () => void;
  responsiveLayout?: boolean;
  loWellFormed?: boolean;
}

// This is the state of our activity editing that is undoable
export type EditorUpdate = {
  title: string;
  content: ActivityModelSchema;
  objectives: ObjectiveMap;
  tags: ResourceId[];
};

// The activity editor
type InlineActivityEditorState = {
  refreshNonce: number;
  pendingRefresh: boolean;
};

export class InlineActivityEditor extends React.Component<
  ActivityEditorProps,
  InlineActivityEditorState
> {
  ref: any;
  modelUpdatedHandler: EventListener;
  postUndoableHandler: EventListener;
  requestMediaHandler: EventListener;
  customEventHandler: EventListener;

  constructor(props: ActivityEditorProps) {
    super(props);

    this.update = this.update.bind(this);
    this.ref = React.createRef();
    this.state = {
      refreshNonce: 0,
      pendingRefresh: false,
    };

    this.modelUpdatedHandler = ((event: Event) => {
      const e = event as CustomEvent;
      e.preventDefault();
      e.stopPropagation();

      // Convert it back to using 'content', instead of 'model'
      this.update({ content: Object.assign({}, e.detail.model) });
    }) as EventListener;

    this.postUndoableHandler = ((event: Event) => {
      const e = event as CustomEvent;
      e.preventDefault();
      e.stopPropagation();

      this.props.onPostUndoable(e.detail.undoable);
    }) as EventListener;

    this.requestMediaHandler = ((event: Event) => {
      const e = event as CustomEvent;
      e.preventDefault();
      e.stopPropagation();

      selectImage(this.props.projectSlug).then((result) => {
        if (result) {
          e.detail.continuation(result);
        } else {
          e.detail.continuation(undefined, 'error');
        }
      });
    }) as EventListener;

    this.customEventHandler = ((event: Event) => {
      const e = event as CustomEvent;
      // The page editor owns persistence; let this request reach its listener.
      if (
        this.props.supportsLtiConfiguration &&
        ['ltiAuthoringPrepare', 'ltiAuthoringSave', 'ltiAuthoringClose'].includes(
          e.detail.payload?.eventName,
        )
      )
        return;
      e.preventDefault();
      e.stopPropagation();

      const { payload, continuation } = e.detail;

      if (payload?.eventName === 'refreshActivity') {
        this.setState({ pendingRefresh: true }, () => continuation?.(true));
        return;
      }

      continuation?.(null);
    }) as EventListener;
  }

  componentDidMount() {
    if (this.ref !== null) {
      this.ref.current.addEventListener('modelUpdated', this.modelUpdatedHandler);
      this.ref.current.addEventListener('postUndoable', this.postUndoableHandler);
      this.ref.current.addEventListener('requestMedia', this.requestMediaHandler);
      this.ref.current.addEventListener('customEvent', this.customEventHandler);
    }
  }

  componentWillUnmount() {
    if (this.ref?.current) {
      this.ref.current.removeEventListener('modelUpdated', this.modelUpdatedHandler);
      this.ref.current.removeEventListener('postUndoable', this.postUndoableHandler);
      this.ref.current.removeEventListener('requestMedia', this.requestMediaHandler);
      this.ref.current.removeEventListener('customEvent', this.customEventHandler);
    }
  }

  componentDidUpdate(prevProps: Readonly<ActivityEditorProps>) {
    if (this.state.pendingRefresh && prevProps.model !== this.props.model) {
      this.setState((state) => ({
        refreshNonce: state.refreshNonce + 1,
        pendingRefresh: false,
      }));
    }
  }

  update(update: Partial<EditorUpdate>) {
    const syncedUpdate = this.syncObjectivesWithParts(update);
    const combined = Object.assign(
      {},
      {
        title: this.props.title,
        content: this.props.model,
        objectives: this.props.objectives,
        tags: this.props.tags,
      },
      syncedUpdate,
    );

    this.props.onEdit(combined);
  }

  // Parts can be added or removed in multi-part activities
  syncObjectivesWithParts(update: Partial<EditorUpdate>) {
    if (update.content !== undefined) {
      const objectives = this.props.objectives;
      const parts = valueOr(update.content.authoring.parts, []);
      const partIds = parts
        .map((p: any) => valueOr(String(p.id), ''))
        .reduce((m: any, id: string) => {
          m[id] = true;
          return m;
        }, {});

      this.removeMissingPartIds(objectives, partIds);
      this.addMissingPartIds(objectives, partIds);

      return Object.assign({}, update, { objectives });
    }
    return update;
  }

  removeMissingPartIds(objectives: ObjectiveMap, partIds: Record<string, boolean>): void {
    Object.keys(objectives).forEach((pId) => {
      if (partIds[pId] === undefined) {
        delete objectives[pId];
      }
    });
  }

  // Newly added parts have no attached objectives
  addMissingPartIds(objectives: ObjectiveMap, partIds: Record<string, boolean>): void {
    Object.keys(partIds).forEach((pId) => {
      if (objectives[pId.toString()] === undefined) {
        objectives[pId] = [];
      }
    });
  }

  // Activity bank question header (Figma 534:14459): title with Edit title, then the
  // revision history link and the question controls.
  renderBankedHeader(onTitleEdit: (title: string) => void) {
    const { title, editMode, canRemove, onDuplicate, onRemove } = this.props;

    return (
      <div className="flex flex-wrap items-center gap-x-4 gap-y-2 py-2">
        <div className="flex min-w-[12rem] flex-1 items-baseline gap-1.5 [overflow-wrap:anywhere]">
          <TextEditor
            onEdit={onTitleEdit}
            model={title}
            showAffordances={true}
            size="large"
            allowEmptyContents={false}
            editMode={editMode}
            label="Edit title"
            affordanceClassName={classNames(buttonClasses('text'), 'shrink-0 whitespace-nowrap')}
            affordanceAriaLabel={`Edit title of ${title}`}
            titleFontWeight={500}
          />
        </div>

        <div className="ml-auto flex shrink-0 items-center gap-4">
          {this.props.revisionHistoryLink && (
            <Button
              variant="text"
              href={`/workspaces/course_author/${this.props.projectSlug}/curriculum/${this.props.activitySlug}/history`}
              iconLeft={<ClockIcon />}
              aria-label={`View revision history of ${title}`}
            >
              View revision history
            </Button>
          )}
          {this.props.customToolbarItems && <this.props.customToolbarItems />}
          {onDuplicate && (
            <button
              type="button"
              className={BANKED_ICON_BUTTON_CLASSES}
              onClick={onDuplicate}
              aria-label={`Copy ${title}`}
              title="Copy"
            >
              <CopyIcon />
            </button>
          )}
          <button
            type="button"
            className={BANKED_ICON_BUTTON_CLASSES}
            disabled={!(editMode && canRemove)}
            onClick={onRemove}
            aria-label={`Delete ${title}`}
            title="Delete"
          >
            <TrashIcon />
          </button>
        </div>
      </div>
    );
  }

  render() {
    const { authoringElement, contentBreaksExist, variables } = this.props;

    const onTitleEdit = (title: string) => {
      this.update({ title });
    };

    const webComponentProps = {
      key: `${this.props.activityId}-${this.state.refreshNonce}`,
      activity_id: `activity_${this.props.activityId}`,
      model: JSON.stringify(this.props.model),
      editmode: new Boolean(this.props.editMode).toString(),
      responsivelayout: new Boolean(this.props.responsiveLayout).toString(),
      projectslug: this.props.projectSlug,
      authoringcontext: JSON.stringify({
        contentBreaksExist,
        supportsLtiConfiguration: this.props.supportsLtiConfiguration === true,
        variables,
        optionalContentTypes: this.props.optionalContentTypes,
      }),
    };

    const parts = valueOr(this.props.model.authoring.parts, []);
    const partIds = parts.map((p: any) => p.id);

    const maybeTags = this.props.banked ? (
      <div className="card">
        <div className="card-body">
          <div className="card-title">Tags</div>
          <Tags
            selected={this.props.tags}
            editMode={this.props.editMode}
            projectSlug={webComponentProps.projectslug}
            tags={this.props.allTags}
            onRegisterNewTag={this.props.onRegisterNewTag}
            onEdit={(tags) => this.update({ tags })}
          />
        </div>
      </div>
    ) : null;

    const DuplicateButton = (
      <button
        className="btn btn-link"
        onClick={this.props.onDuplicate}
        data-bs-toggle="tooltip"
        data-bs-placement="top"
        title="Duplicate this question"
      >
        <i className="fa-solid fa-clone mr-2 fa-align-center"></i>
      </button>
    );

    const header = this.props.banked ? (
      this.renderBankedHeader(onTitleEdit)
    ) : (
      <div className="d-flex align-items-baseline flex-grow-1 mr-2">
        <TextEditor
          onEdit={onTitleEdit}
          model={this.props.title}
          showAffordances={true}
          size="large"
          allowEmptyContents={false}
          editMode={this.props.editMode}
        />

        <div className="ml-auto mr-2">
          {this.props.revisionHistoryLink && (
            <a
              className="dropdown-item ml-auto"
              href={`/workspaces/course_author/${this.props.projectSlug}/curriculum/${this.props.activitySlug}/history`}
            >
              <i className="fas fa-history mr-1"></i> View revision history
            </a>
          )}
        </div>

        <div className={styles.toolbar}>
          {this.props.customToolbarItems && <this.props.customToolbarItems />}
          {this.props.onDuplicate && DuplicateButton}
          <DeleteButton
            className="ml-2"
            editMode={this.props.editMode && this.props.canRemove}
            onClick={this.props.onRemove}
          />
        </div>
      </div>
    );

    return (
      <div
        className={classNames(styles.inlineActivityEditor, 'activity-editor')}
        data-qa="activity"
      >
        {header}
        <ActivityLOs
          partIds={partIds}
          editMode={this.props.editMode}
          projectSlug={webComponentProps.projectslug}
          objectives={this.props.objectives}
          allObjectives={this.props.allObjectives}
          loWellFormed={this.props.loWellFormed}
          onRegisterNewObjective={this.props.onRegisterNewObjective}
          onEdit={(objectives) => this.update({ objectives })}
        />
        {maybeTags}
        <div ref={this.ref}>{React.createElement(authoringElement, webComponentProps as any)}</div>
      </div>
    );
  }
}
