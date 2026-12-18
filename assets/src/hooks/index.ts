import LiveReact from 'phoenix_live_react';
import { AccessibleFilterDropdown } from './accessible_filter_dropdown';
import { ActivityDetailHooks } from './activity_detail_hooks';
import { AdaptiveDialogueSync } from './adaptive_dialogue_sync';
import { AdaptiveIframeResize } from './adaptive_iframe_resize';
import { AdaptivePreviewPanel } from './adaptive_preview_panel';
import { AnnotationBubbles } from './annotation_bubbles';
import { AutoSelect } from './auto_select';
import { BeforeUnloadListener } from './before_unload';
import { BrowserTimezoneForm } from './browser_timezone_form';
import { CheckboxListener } from './checkbox_listener';
import { ChunkLogsDetails, ChunkLogsViewer } from './chunk_logs_viewer';
import { ClickOutside } from './click_outside';
import { ClickExecJS, HoverAway } from './click_variations';
import { ConditionalToggle } from './conditional_toggle';
import { ContainerToggleAriaLabel } from './container_toggle_aria_label';
import { CopyListener } from './copy_listener';
import { CopyToClipboard } from './copy_to_clipboard';
import { Countdown } from './countdown';
import { CountdownTimer } from './countdown_timer';
import { CustomFocusWrap } from './custom_focus_wrap';
import { DashboardSectionChrome } from './dashboard_section_chrome';
import { DashboardTileGroupResize } from './dashboard_tile_group_resize';
import { DateTimeLocalInputListener } from './datetimelocal_input_listener';
import { DebouncedTextInputListener } from './debounced_text_input_listener';
import { DelayedSubmit } from './delayed_submit';
import { DisableSubmitted } from './disable_submitted';
import { DragSource, DropTarget } from './dragdrop';
import { DropdownListFocus } from './dropdown_list_focus';
import { EmailList } from './email_list';
import { EndDateTimer } from './end_date_timer';
import { EvaluateMathJaxExpressions } from './evaluate_mathjax_expressions';
import { ExpandContainers } from './expand_containers';
import { ExplainObjectiveButton } from './explain_objective_button';
import { FixedNavigationBar } from './fixed_navigation_bar';
import { GlobalTooltip } from './global_tooltip';
import { GraphNavigation } from './graph';
import { HierarchySelector } from './hierarchy_selector';
import { HighlightCode } from './highlight_code';
import { HomeMobileTabs } from './home_mobile_tabs';
import { IframeLoadState } from './iframe_load_state';
import { InputAutoSelect } from './input_auto_select';
import { InstructorPreviewCustomization } from './instructor_preview_customization';
import { KeepInViewport } from './keep_in_viewport';
import { KeepScrollAtBottom } from './keep_scroll_at_bottom';
import { ListNavigatorDropdown } from './list_navigator_dropdown';
import { LiveModal } from './live_modal';
import { LoadSurveyScripts } from './load_survey_scripts';
import { LtiConnectInstructions } from './lti_connect_instructions';
import { ManualGradingMobileFocus } from './manual_grading_mobile_focus';
import { MathPrototype } from './math_prototype';
import { ModalLaunch } from './modal';
import { MonacoEditor } from './monaco_editor';
import { NavigationGuard } from './navigation_guard';
import { OnMountAndUpdate } from './on_mount_and_update';
import { OverflowChipList } from './overflow_chip_list';
import { PageContentHooks } from './page_content_hooks';
import { FirePageTrigger } from './page_trigger';
import { PointMarkers } from './point_markers';
import { PreserveScrollAnchor } from './preserve_scroll_anchor';
import { PreviewAlternativesTabs } from './preview_alternatives_tabs';
import { PreviewViewSelector } from './preview_view_selector';
import { ProgressTileChart } from './progress_tile_chart';
import { ProjectsTypeahead } from './projects_typeahead';
import { ReactToLiveView } from './react_to_liveview';
import { ReadMoreToggle } from './read_more_toggle';
import { Recaptcha } from './recaptcha';
import { RemoveCheckboxSelection } from './remove_checkbox_selection';
import { RenderedActivityIframeState } from './rendered_activity_iframe_state';
import { ResizeListener } from './resize_listener';
import { ReviewActivity } from './review_activity';
import { SaveCookiePreferences } from './save_cookie_preferences';
import {
  ScoreAsYouGoNavigationNotice,
  ScoreAsYouGoSavedWorkNotice,
} from './score_as_you_go_saved_work_notice';
import {
  ScoringChip,
  ScoringEnterGuard,
  ScoringHeading,
  ScoringRevealFocus,
  ScoringScoreInput,
  ScoringTabs,
} from './scoring_inputs';
import { ScrollToTheTop } from './scroll_to_the_top';
import { Scroller } from './scroller';
import { SectionCreatedUrlCleanup } from './section_created_url_cleanup';
import { SelectListener } from './select_listener';
import { SessionBannerDismiss } from './session_banner_dismiss';
import { ShowTeaser } from './show_teaser';
import { SliderScroll } from './slider_scroll';
import { StickyTechSupportButton } from './sticky_tech_support_button';
import { StudentDistributionMatrixLabels } from './student_distribution_matrix_labels';
import { StudentDistributionRegionKeydown } from './student_distribution_region_keydown';
import { StudentSupportChart } from './student_support_chart';
import { StudentSupportParametersMatrix } from './student_support_parameters_matrix';
import { SubmitForm } from './submit_form';
import { SubmitTechSupportForm } from './submit_tech_support_form';
import { SyncChevronState } from './sync_chevron_state';
import { SystemMessage } from './system_message';
import { TagsComponent } from './tags_component';
import { TextInputListener } from './text_input_listener';
import { TextareaListener } from './textarea_listener';
import { ThemeToggle } from './theme_toggle';
import { AutoHideTooltip, Popover, TooltipInit, TooltipWithTarget } from './tooltip';
import { VideoPlayer } from './video_player';
import { PauseOthersOnSelected, VideoPreview } from './video_preview';
import { WakeUpDot } from './wakeup_dot';

export const Hooks = {
  AdaptiveIframeResize,
  ActivityDetailHooks,
  AdaptivePreviewPanel,
  AdaptiveDialogueSync,
  AccessibleFilterDropdown,
  AnnotationBubbles,
  BrowserTimezoneForm,
  DebouncedTextInputListener,
  GlobalTooltip,
  WakeUpDot,
  ExplainObjectiveButton,
  ExpandContainers,
  ShowTeaser,
  FirePageTrigger,
  DelayedSubmit,
  GraphNavigation,
  DropTarget,
  DragSource,
  HomeMobileTabs,
  InstructorPreviewCustomization,
  ModalLaunch,
  InputAutoSelect,
  IframeLoadState,
  ProjectsTypeahead,
  ProgressTileChart,
  PreviewAlternativesTabs,
  RenderedActivityIframeState,
  TextInputListener,
  ReviewActivity,
  CheckboxListener,
  SelectListener,
  DateTimeLocalInputListener,
  CopyListener,
  SystemMessage,
  MonacoEditor,
  TooltipInit,
  TooltipWithTarget,
  AutoHideTooltip,
  Popover,
  ClickExecJS,
  HoverAway,
  BeforeUnloadListener,
  NavigationGuard,
  DropdownListFocus,
  KeepInViewport,
  ScoringEnterGuard,
  ScoringScoreInput,
  ScoringChip,
  ScoringTabs,
  ScoringHeading,
  ScoringRevealFocus,
  ThemeToggle,
  LtiConnectInstructions,
  ManualGradingMobileFocus,
  MathPrototype,
  HierarchySelector,
  TextareaListener,
  LiveReact,
  SubmitForm,
  LoadSurveyScripts,
  LiveModal,
  ListNavigatorDropdown,
  PreviewViewSelector,
  EmailList,
  ClickOutside,
  ChunkLogsDetails,
  ChunkLogsViewer,
  Scroller,
  ResizeListener,
  KeepScrollAtBottom,
  SessionBannerDismiss,
  SliderScroll,
  VideoPlayer,
  VideoPreview,
  PauseOthersOnSelected,
  PointMarkers,
  PreserveScrollAnchor,
  AutoSelect,
  CustomFocusWrap,
  Countdown,
  CountdownTimer,
  DashboardSectionChrome,
  DashboardTileGroupResize,
  EndDateTimer,
  EvaluateMathJaxExpressions,
  HighlightCode,
  PageContentHooks,
  ReactToLiveView,
  DisableSubmitted,
  Recaptcha,
  OnMountAndUpdate,
  OverflowChipList,
  FixedNavigationBar,
  SubmitTechSupportForm,
  StickyTechSupportButton,
  StudentDistributionMatrixLabels,
  StudentDistributionRegionKeydown,
  StudentSupportChart,
  StudentSupportParametersMatrix,
  SyncChevronState,
  ConditionalToggle,
  CopyToClipboard,
  ReadMoreToggle,
  RemoveCheckboxSelection,
  TagsComponent,
  SaveCookiePreferences,
  ScrollToTheTop,
  SectionCreatedUrlCleanup,
  ContainerToggleAriaLabel,
  ScoreAsYouGoNavigationNotice,
  ScoreAsYouGoSavedWorkNotice,
};
