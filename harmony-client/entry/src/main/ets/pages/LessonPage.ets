import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { YktApi } from '../common/Api';
import { CacheStore } from '../common/FileCache';
import { PdfExporter } from '../common/PdfExport';
import { LessonSocket } from '../common/Socket';
import { Store } from '../common/Store';
import { CloudClient, AiAnswer } from '../common/CloudClient';
import { SlideMedia } from '../common/SlideMedia';
import { Account, AnswerResult, LessonEntry, Presentation, Problem, ProblemOption, Slide } from '../common/Models';

interface LessonParams {
  lessonId: string;
  offline: boolean;
}

interface WsSlide {
  pres: string;
  si: number;
  sid: string;
}

interface WsEvent {
  op: string;
  slide: WsSlide;
  presentation: Object;
  problem: Object;
  slideindex: number;
  slideid: string;
  message?: string;
  presentationid?: string;
  pres?: string;
  si?: number;
  index?: number;
  /** 新推送题目时，服务端把限时与起始时间放在事件根节点。 */
  limit?: number;
  Limit?: number;
  dt?: number;
  now?: number;
  prob?: string;
  problemid?: string;
  problemId?: string;
  ProblemID?: string;
  remark?: Object;
}

const BAR_IDLE_MS: number = 6000;
const BAR_FADE_MS: number = 250;

@Entry
@Component
struct LessonPage {
  @State presentation: Presentation | null = null;
  @State page: number = 0;
  @State status: string = '';
  @State connected: boolean = false;
  @State showOverview: boolean = false;
  @State showProblems: boolean = false;
  @State problems: Problem[] = [];
  @State answers: Map<string, string> = new Map();
  @State submitting: string = '';
  @State aiBusy: string = '';
  @State exporting: boolean = false;
  @State exportStatus: string = '';
  @State nowTs: number = Date.now();
  @State followTeacher: boolean = true;
  @State chromeVisible: boolean = true;
  @State chromeInteractive: boolean = true;

  private deadlines: Map<string, number> = new Map();
  private closedProblems: Set<string> = new Set();
  private ticker: number = -1;
  private chromeTimer: number = -1;
  private chromeHideTimer: number = -1;
  private chromeShowTimer: number = -1;

  private lessonId: string = '';
  private offline: boolean = false;
  private entry: LessonEntry | null = null;
  private socket: LessonSocket | null = null;
  private presentationId: string = '';
  private loadingId: string = '';
  private context: common.UIAbilityContext | null = null;
  private infoTried: boolean = false;
  private pendingIndex: number = -1;
  /** 暂停跟随后老师的最新课件与页码（0 基页码，-1 表示未记录）。 */
  private pendingPresentationId: string = '';
  private pendingPage: number = -1;
  private saving: boolean = false;

  aboutToAppear(): void {
    this.context = getContext(this) as common.UIAbilityContext;
    const params = router.getParams() as LessonParams;
    this.lessonId = params !== undefined && params !== null && params.lessonId !== undefined ? params.lessonId : '';
    this.offline = params !== undefined && params !== null && params.offline === true;
    this.ticker = setInterval(() => {
      this.nowTs = Date.now();
    }, 1000);
    this.showChrome();

    this.entry = Store.shared().entries.get(this.lessonId) ?? null;
    if (this.entry === null) {
      const cached = CacheStore.loadPresentation(this.context, this.lessonId);
      if (cached !== null) {
        this.applyPresentation(cached, -1);
        this.status = '离线课件';
        return;
      }
      this.status = '课堂会话已失效，请重新进入课堂';
      return;
    }
    const cached = Store.shared().presentations.get(this.lessonId);
    if (cached !== undefined) {
      this.applyPresentation(cached, -1);
    } else {
      const disk = CacheStore.loadPresentation(this.context, this.lessonId);
      if (disk !== null) {
        this.applyPresentation(disk, -1);
        this.status = '已加载上次缓存的课件，等待老师放映…';
      } else {
        this.status = '正在等待老师放映课件…';
      }
    }
    if (!this.offline) {
      this.connect();
    }
  }

  aboutToDisappear(): void {
    if (this.socket !== null) {
      this.socket.close();
      this.socket = null;
    }
    if (this.ticker !== -1) {
      clearInterval(this.ticker);
      this.ticker = -1;
    }
    this.clearChromeTimers();
  }

  private clearChromeTimers(): void {
    if (this.chromeTimer !== -1) {
      clearTimeout(this.chromeTimer);
      this.chromeTimer = -1;
    }
    if (this.chromeHideTimer !== -1) {
      clearTimeout(this.chromeHideTimer);
      this.chromeHideTimer = -1;
    }
    if (this.chromeShowTimer !== -1) {
      clearTimeout(this.chromeShowTimer);
      this.chromeShowTimer = -1;
    }
  }

  /** 显示顶部状态栏与底部工具栏，并重新开始 6 秒空闲计时。 */
  private showChrome(): void {
    if (this.chromeTimer !== -1) {
      clearTimeout(this.chromeTimer);
      this.chromeTimer = -1;
    }
    if (this.chromeHideTimer !== -1) {
      clearTimeout(this.chromeHideTimer);
      this.chromeHideTimer = -1;
    }
    if (this.chromeShowTimer !== -1) {
      clearTimeout(this.chromeShowTimer);
      this.chromeShowTimer = -1;
    }
    const wasHidden = !this.chromeVisible || !this.chromeInteractive;
    this.chromeInteractive = true;
    if (wasHidden) {
      this.chromeShowTimer = setTimeout(() => {
        this.chromeShowTimer = -1;
        this.chromeVisible = true;
      }, 20);
    } else {
      this.chromeVisible = true;
    }
    this.chromeTimer = setTimeout(() => {
      this.chromeTimer = -1;
      this.hideChrome(true);
    }, BAR_IDLE_MS);
  }

  /** 完全隐藏顶部状态栏与底部工具栏；淡化结束后设成不可见，避免透明按钮仍可点击。 */
  private hideChrome(animate: boolean): void {
    if (this.chromeTimer !== -1) {
      clearTimeout(this.chromeTimer);
      this.chromeTimer = -1;
    }
    if (this.chromeHideTimer !== -1) {
      clearTimeout(this.chromeHideTimer);
      this.chromeHideTimer = -1;
    }
    if (this.chromeShowTimer !== -1) {
      clearTimeout(this.chromeShowTimer);
      this.chromeShowTimer = -1;
    }
    this.chromeVisible = false;
    if (!animate) {
      this.chromeInteractive = false;
      return;
    }
    this.chromeHideTimer = setTimeout(() => {
      this.chromeHideTimer = -1;
      if (!this.chromeVisible) {
        this.chromeInteractive = false;
      }
    }, BAR_FADE_MS + 10);
  }

  private toggleChrome(): void {
    if (this.chromeVisible) {
      this.hideChrome(true);
    } else {
      this.showChrome();
    }
  }

  // ---------------- 跟随老师 / 手动翻页 ----------------

  private shouldFollowTeacher(): boolean {
    return this.followTeacher || this.presentation === null;
  }

  private pauseFollowForManual(): void {
    if (!this.followTeacher) {
      return;
    }
    // 先把老师当前所在课件与页码保存下来，恢复跟随时可直接跳回。
    this.rememberTeacherPosition(this.presentation !== null ? this.presentation.id : this.presentationId, this.page);
    this.followTeacher = false;
    promptAction.showToast({ message: '已暂停跟随，可自行翻页' });
  }

  private toggleFollow(): void {
    if (this.followTeacher) {
      this.rememberTeacherPosition(this.presentation !== null ? this.presentation.id : this.presentationId, this.page);
      this.followTeacher = false;
      promptAction.showToast({ message: '已暂停跟随，可自行翻页' });
      return;
    }
    this.followTeacher = true;
    this.resumeTeacherPresentation();
  }

  private rememberTeacherPosition(pres: string, pageIndex: number): void {
    if (pres !== undefined && pres !== null && pres.length > 0) {
      this.pendingPresentationId = pres;
    }
    if (pageIndex >= 0) {
      this.pendingPage = pageIndex;
    }
  }

  /** 恢复跟随时直接跳到老师当前所在的课件和页码。 */
  private resumeTeacherPresentation(): void {
    const pres = this.pendingPresentationId;
    const target = this.pendingPage;
    this.pendingPresentationId = '';
    this.pendingPage = -1;
    const currentId = this.presentation === null ? '' : this.presentation.id;
    if (pres.length > 0 && pres !== currentId) {
      this.presentationId = pres;
      this.load(pres, target);
    } else if (target >= 0) {
      this.page = this.clampPage(target);
    }
    promptAction.showToast({ message: '已恢复跟随教师课件' });
  }

  private goPage(target: number): void {
    if (this.presentation === null || this.presentation.slides.length === 0) {
      return;
    }
    this.page = Math.max(0, Math.min(target, this.presentation.slides.length - 1));
  }

  private clampPage(target: number): number {
    if (this.presentation === null || this.presentation.slides.length === 0) {
      return 0;
    }
    return Math.max(0, Math.min(target, this.presentation.slides.length - 1));
  }

  private account(): Account | null {
    return Store.shared().active();
  }

  private connect(): void {
    const account = this.account();
    if (account === null || this.entry === null) {
      return;
    }
    if (this.socket !== null) {
      this.socket.close();
    }
    const socket = new LessonSocket(this.lessonId, this.entry.lessonToken, account.uid, account.cookie);
    socket.onOpen = () => {
      this.connected = true;
      if (this.presentation === null && this.status.length === 0) {
        this.status = '已连接，等待课件…';
      }
      this.tryLessonInfo();
    };
    socket.onClosed = (reason: string) => {
      this.connected = false;
      this.status = reason;
    };
    socket.onEvent = (event: Object) => {
      this.handle(event as WsEvent);
    };
    this.socket = socket;
    socket.connect();
  }

  // ---------------- WebSocket 事件 ----------------

  private handle(event: WsEvent): void {
    if (event.op === undefined || event.op === null) {
      return;
    }
    const op = event.op;
    hilog.info(0x0000, 'Hyacinthus', 'ws event op=%{public}s', op);
    if (op === 'hello') {
      this.handleHello(event);
      return;
    }
    if (op === 'showpresentation' || op === 'presentation') {
      this.handleShowPresentation(event);
      return;
    }
    if (op === 'slidenav' || op === 'slide' || op === 'slideupdated' ||
      op === 'presentationon' || op === 'slideshow') {
      this.handleSlideEvent(event);
      return;
    }
    if (op === 'presentationupdated' || op === 'presentationcreated') {
      this.handlePresentationUpdated(event);
      return;
    }
    if (op === 'extendtime') {
      this.handleExtendTime(event);
      return;
    }
    if (op === 'probleminfo') {
      this.handleProblemInfo(event);
      return;
    }
    if (op === 'unlockproblem' || op === 'problem') {
      this.handleProblem(event);
      return;
    }
    if (op === 'problemfinished') {
      this.markProblemClosed(this.eventProblemId(event));
      return;
    }
    if (op === 'problemremark') {
      this.handleProblemRemark(event);
      return;
    }
    if (op === 'lessonfinished') {
      this.status = '课堂已结束';
      const account = Store.shared().active();
      if (account !== null) {
        CloudClient.shared().reportLessonEnd(account.uid, this.lessonId);
      }
      return;
    }
    if (op === 'showfinished' || op === 'presentationoff' || op === 'presentationstop') {
      this.status = this.presentation === null
        ? '老师已结束课件放映' : '老师已结束课件放映，可继续查看课件';
      return;
    }
  }

  private recordString(record: Record<string, Object>, key: string): string {
    const value = record[key];
    if (value === undefined || value === null) {
      return '';
    }
    return value.toString();
  }

  private recordNumber(record: Record<string, Object>, key: string, fallback: number): number {
    const value = record[key];
    if (value === undefined || value === null) {
      return fallback;
    }
    const parsed = Number(value);
    return isNaN(parsed) ? fallback : parsed;
  }

  private eventPresentationId(event: WsEvent): string {
    let id = '';
    if (event.presentation !== undefined && event.presentation !== null) {
      id = this.presentationIdOf(event.presentation);
    }
    if (id.length === 0 && event.presentationid !== undefined && event.presentationid !== null) {
      id = event.presentationid.toString();
    }
    if (id.length === 0 && event.pres !== undefined && event.pres !== null) {
      id = event.pres.toString();
    }
    if (id.length === 0 && event.slide !== undefined && event.slide !== null
      && event.slide.pres !== undefined && event.slide.pres !== null) {
      id = event.slide.pres.toString();
    }
    return id;
  }

  private eventRawIndex(event: WsEvent): number {
    let raw = -1;
    if (event.slide !== undefined && event.slide !== null
      && event.slide.si !== undefined && event.slide.si !== null) {
      raw = Number(event.slide.si);
    }
    if (raw < 0 && event.slideindex !== undefined && event.slideindex !== null) {
      raw = Number(event.slideindex);
    }
    if (raw < 0 && event.si !== undefined && event.si !== null) {
      raw = Number(event.si);
    }
    if (raw < 0 && event.index !== undefined && event.index !== null) {
      raw = Number(event.index);
    }
    return raw;
  }

  private eventSid(event: WsEvent): string {
    if (event.slideid !== undefined && event.slideid !== null && event.slideid.length > 0) {
      return event.slideid;
    }
    if (event.slide !== undefined && event.slide !== null
      && event.slide.sid !== undefined && event.slide.sid !== null) {
      return event.slide.sid;
    }
    return '';
  }

  private eventProblemId(event: WsEvent): string {
    let id = '';
    if (event.problem !== undefined && event.problem !== null) {
      const parsed = YktApi.shared().parseProblem(event.problem, '');
      if (parsed !== null) {
        id = parsed.id;
      }
      if (id.length === 0) {
        const node = event.problem as Record<string, Object>;
        id = this.recordString(node, 'prob');
        if (id.length === 0) {
          id = this.recordString(node, 'problemid');
        }
        if (id.length === 0) {
          id = this.recordString(node, 'problemId');
        }
        if (id.length === 0) {
          id = this.recordString(node, 'ProblemID');
        }
      }
    }
    if (id.length === 0 && event.prob !== undefined && event.prob !== null) {
      id = event.prob.toString();
    }
    if (id.length === 0 && event.problemid !== undefined && event.problemid !== null) {
      id = event.problemid.toString();
    }
    if (id.length === 0 && event.problemId !== undefined && event.problemId !== null) {
      id = event.problemId.toString();
    }
    if (id.length === 0 && event.ProblemID !== undefined && event.ProblemID !== null) {
      id = event.ProblemID.toString();
    }
    return id.trim();
  }

  private eventLimit(event: WsEvent): number {
    if (event.limit !== undefined && event.limit !== null) {
      return Number(event.limit);
    }
    if (event.Limit !== undefined && event.Limit !== null) {
      return Number(event.Limit);
    }
    if (event.problem !== undefined && event.problem !== null) {
      const node = event.problem as Record<string, Object>;
      const value = this.recordNumber(node, 'limit', this.recordNumber(node, 'Limit', -1));
      if (value !== -1) {
        return value;
      }
    }
    return -1;
  }

  private handleHello(event: WsEvent): void {
    if (event.message !== undefined && event.message !== null && event.message.length > 0) {
      hilog.warn(0x0000, 'Hyacinthus', 'hello rejected: %{public}s', event.message);
      this.status = '课堂连接鉴权失败，请点底部「重连」';
      return;
    }
    const rawIndex = this.eventRawIndex(event);
    const rawPres = this.eventPresentationId(event);
    const activeId = this.presentation === null ? this.presentationId : this.presentation.id;
    let target = -1;
    if (rawIndex >= 0) {
      if (rawPres.length > 0 && rawPres !== activeId) {
        target = this.toPage(rawIndex);
      } else {
        target = this.pageForSlide(rawIndex, this.eventSid(event));
      }
    }
    if (target >= 0) {
      this.pendingIndex = target;
    }
    hilog.info(0x0000, 'Hyacinthus', 'hello si=%{public}d page=%{public}d pres=%{public}s',
      rawIndex, target, rawPres);
    if (rawPres.length === 0) {
      if (this.presentation === null) {
        this.status = '已连接课堂，等待老师放映课件…';
      }
      this.tryLessonInfo();
      return;
    }
    if (this.presentation === null || rawPres !== this.presentation.id) {
      this.presentationId = rawPres;
      this.load(rawPres, target);
    } else if (target >= 0) {
      this.page = this.clampPage(target);
      this.pendingIndex = -1;
    }
  }

  private handleShowPresentation(event: WsEvent): void {
    const pres = this.eventPresentationId(event);
    const activeId = this.presentation === null ? this.presentationId : this.presentation.id;
    const presChanged = pres.length > 0 && pres !== activeId;
    const rawIndex = this.eventRawIndex(event);
    let pageIndex = -1;
    if (rawIndex >= 0) {
      if (presChanged || this.presentation === null) {
        pageIndex = this.toPage(rawIndex);
      } else {
        pageIndex = this.pageForSlide(rawIndex, this.eventSid(event));
      }
    }
    if (pres.length === 0) {
      if (this.presentation === null) {
        this.tryLessonInfo();
      }
      return;
    }
    if (this.shouldFollowTeacher()) {
      if (presChanged) {
        this.presentationId = pres;
        this.pendingIndex = pageIndex >= 0 ? pageIndex : -1;
        this.load(pres, pageIndex);
      } else if (pageIndex >= 0) {
        this.page = this.clampPage(pageIndex);
      }
    } else {
      this.rememberTeacherPosition(pres, pageIndex);
      if (pageIndex >= 0) {
        this.status = '老师在第 ' + (pageIndex + 1) + ' 页 · 已暂停跟随';
      }
    }
  }

  private handlePresentationUpdated(event: WsEvent): void {
    const pres = this.eventPresentationId(event);
    if (pres.length === 0) {
      return;
    }
    if (this.shouldFollowTeacher()) {
      this.presentationId = pres;
      this.load(pres, -1, true);
    } else {
      this.rememberTeacherPosition(pres, -1);
    }
  }

  private handleSlideEvent(event: WsEvent): void {
    const pres = this.eventPresentationId(event);
    const rawIndex = this.eventRawIndex(event);
    const activeId = this.presentation === null ? this.presentationId : this.presentation.id;
    const presChanged = pres.length > 0 && pres !== activeId;
    let pageIndex = -1;
    if (rawIndex >= 0) {
      if (presChanged || this.presentation === null) {
        pageIndex = this.toPage(rawIndex);
      } else {
        pageIndex = this.pageForSlide(rawIndex, this.eventSid(event));
      }
    }
    if (!this.shouldFollowTeacher()) {
      this.rememberTeacherPosition(pres, pageIndex);
      if (pageIndex >= 0) {
        this.status = '老师在第 ' + (pageIndex + 1) + ' 页 · 已暂停跟随';
      }
      return;
    }
    if (presChanged) {
      this.presentationId = pres;
      this.pendingIndex = pageIndex >= 0 ? pageIndex : -1;
      this.load(pres, pageIndex);
    } else if (pageIndex >= 0) {
      this.page = this.clampPage(pageIndex);
    }
  }

  private handleProblem(event: WsEvent): void {
    const rawNode: Object = event.problem !== undefined && event.problem !== null ? event.problem : event;
    const parsed = YktApi.shared().parseProblem(rawNode, '');
    let id = parsed !== null ? parsed.id : this.eventProblemId(event);
    if (id.length === 0) {
      return;
    }
    let problem: Problem | null = this.findProblem(id);
    if (problem === null && parsed !== null) {
      problem = parsed;
    }
    if (problem === null) {
      this.status = '收到题目但未取到题干，请点「重连」后重试';
      this.refreshPresentation();
      return;
    }
    if (parsed !== null && problem !== parsed) {
      if (problem.body.length === 0 && parsed.body.length > 0) {
        problem.body = parsed.body;
      }
      if (problem.options.length === 0 && parsed.options.length > 0) {
        problem.options = parsed.options;
      }
      if (problem.dt <= 0 && parsed.dt > 0) {
        problem.dt = parsed.dt;
      }
    }
    if (problem.cover.length === 0) {
      const cover = this.findProblemCover(id);
      if (cover.length > 0) {
        problem.cover = cover;
      } else {
        const slide = this.currentSlide();
        if (slide !== null) {
          problem.cover = slide.cover;
        }
      }
    }
    const limit = this.eventLimit(event);
    const dtRaw = event.dt !== undefined && event.dt !== null ? Number(event.dt) : problem.dt;
    if (limit > 0) {
      problem.limit = limit;
    }
    if (dtRaw > 0) {
      problem.dt = dtRaw;
    }
    if (problem.limit > 0) {
      this.registerDeadline(problem);
    }
    this.reopenProblem(id);
    this.mergeProblem(problem);
    promptAction.showToast({ message: '收到新题目' });
  }

  private handleProblemInfo(event: WsEvent): void {
    const id = this.eventProblemId(event);
    if (id.length === 0) {
      return;
    }
    const limit = this.eventLimit(event);
    if (limit <= 0) {
      this.markProblemClosed(id);
      return;
    }
    const nowRaw = event.now !== undefined && event.now !== null ? Number(event.now) : Date.now();
    const dtRaw = event.dt !== undefined && event.dt !== null ? Number(event.dt) : 0;
    const dtMs = dtRaw > 0 ? this.millisOf(dtRaw) : nowRaw;
    const remaining = limit * 1000 - Math.max(0, nowRaw - dtMs);
    this.deadlines.set(id, Date.now() + Math.max(0, remaining));
    this.reopenProblem(id);
    this.nowTs = Date.now();
  }

  private handleExtendTime(event: WsEvent): void {
    const rawNode: Object = event.problem !== undefined && event.problem !== null ? event.problem : event;
    const node = rawNode as Record<string, Object>;
    let id = this.recordString(node, 'problemid');
    if (id.length === 0) {
      id = this.recordString(node, 'prob');
    }
    if (id.length === 0) {
      id = this.recordString(node, 'problemId');
    }
    if (id.length === 0) {
      id = this.eventProblemId(event);
    }
    id = id.trim();
    if (id.length === 0) {
      return;
    }
    let limit = this.recordNumber(node, 'limit', this.recordNumber(node, 'Limit', -1));
    if (limit === -1) {
      limit = this.eventLimit(event);
    }
    let dtRaw = this.recordNumber(node, 'dt', this.recordNumber(node, 'Dt', 0));
    if (dtRaw <= 0) {
      dtRaw = this.recordNumber(node, 'Timestamp', event.dt !== undefined && event.dt !== null ? Number(event.dt) : 0);
    }
    const dtMs = this.millisOf(dtRaw);
    if (limit <= 0) {
      this.deadlines.delete(id);
    } else {
      this.deadlines.set(id, (dtMs > 0 ? dtMs : Date.now()) + limit * 1000);
    }
    this.reopenProblem(id);
    if (!this.hasProblem(id)) {
      const problem = this.findProblem(id);
      if (problem !== null) {
        if (limit > 0) {
          problem.limit = limit;
        }
        if (dtRaw > 0) {
          problem.dt = dtRaw;
        }
        this.mergeProblem(problem);
      }
    }
    this.nowTs = Date.now();
  }

  private handleProblemRemark(event: WsEvent): void {
    let id = '';
    if (event.remark !== undefined && event.remark !== null) {
      const remark = event.remark as Record<string, Object>;
      id = this.recordString(remark, 'prob');
      if (id.length === 0) {
        id = this.recordString(remark, 'problemid');
      }
      if (id.length === 0) {
        id = this.recordString(remark, 'problemId');
      }
    }
    if (id.length === 0) {
      id = this.eventProblemId(event);
    }
    if (id.trim().length > 0) {
      this.markProblemClosed(id.trim());
    }
  }

  /** 老师收题但课堂仍在进行：保留卡片与提交按钮，提交时自动走官方补交通道。 */
  private markProblemClosed(id: string): void {
    if (id === undefined || id === null || id.trim().length === 0) {
      return;
    }
    const problemId = id.trim();
    this.closedProblems.add(problemId);
    this.deadlines.delete(problemId);
    this.nowTs = Date.now();
  }

  /** 老师收题后延长作答时间：恢复倒计时与提交。 */
  private reopenProblem(id: string): void {
    if (id === undefined || id === null || id.length === 0) {
      return;
    }
    if (this.closedProblems.delete(id)) {
      this.nowTs = Date.now();
    }
  }

  private millisOf(dt: number): number {
    if (dt <= 0) {
      return 0;
    }
    return dt > 10000000000 ? dt : dt * 1000;
  }

  private async tryLessonInfo(): Promise<void> {
    if (this.infoTried || this.presentation !== null) {
      return;
    }
    this.infoTried = true;
    const account = this.account();
    const entry = this.entry;
    if (account === null || entry === null) {
      return;
    }
    try {
      const id = await YktApi.shared().lessonInfoId(this.lessonId, entry, account);
      if (id.length > 0 && this.presentation === null) {
        this.presentationId = id;
        this.load(id);
      }
    } catch (error) {
      hilog.info(0x0000, 'Hyacinthus', 'lesson_info failed %{public}s', (error as Error).message);
    }
  }

  private refreshPresentation(): void {
    const id = this.presentationId.length > 0 ? this.presentationId :
      (this.presentation !== null ? this.presentation.id : '');
    if (id.length > 0) {
      this.load(id, -1, true);
    } else {
      this.infoTried = false;
      this.tryLessonInfo();
    }
  }

  /** 服务端 si / slideindex 从 1 开始，数组下标从 0 开始。 */
  private toPage(index: number): number {
    const page = index - 1;
    return page < 0 ? 0 : page;
  }

  /** 优先按课件里的 index / sid 精确匹配，避免跳过无效页后错位。 */
  private pageForSlide(index: number, sid: string): number {
    const presentation = this.presentation;
    if (presentation === null) {
      return this.toPage(index);
    }
    for (let i = 0; i < presentation.slides.length; i++) {
      if (presentation.slides[i].index === index) {
        return i;
      }
    }
    if (sid !== undefined && sid !== null && sid.length > 0) {
      for (let i = 0; i < presentation.slides.length; i++) {
        if (presentation.slides[i].id === sid) {
          return i;
        }
      }
    }
    return this.toPage(index);
  }

  private presentationIdOf(node: Object): string {
    if (node === undefined || node === null) {
      return '';
    }
    if (typeof node === 'string') {
      return node as string;
    }
    if (typeof node === 'number') {
      return (node as number).toString();
    }
    const record = node as Record<string, Object>;
    const raw = record['id'] !== undefined ? record['id'] : record['presentation_id'];
    if (raw !== undefined && raw !== null) {
      return raw.toString();
    }
    return '';
  }

  private registerDeadline(problem: Problem): void {
    if (problem.limit <= 0) {
      return;
    }
    let base = problem.dt;
    if (base <= 0) {
      base = Date.now();
    } else if (base < 1000000000000) {
      base = base * 1000;
    }
    this.deadlines.set(problem.id, base + problem.limit * 1000);
  }

  private countdown(problem: Problem): string {
    if (this.closedProblems.has(problem.id)) {
      return '已收题 · 可补答';
    }
    const deadline = this.deadlines.get(problem.id);
    if (deadline === undefined) {
      return '不限时';
    }
    const left = deadline - this.nowTs;
    if (left <= 0) {
      return '已超时 · 可补答';
    }
    const seconds = Math.ceil(left / 1000);
    const text = Math.floor(seconds / 60) + ':' + (seconds % 60 < 10 ? '0' : '') + (seconds % 60);
    return '剩余 ' + text;
  }

  private countdownWarning(problem: Problem): boolean {
    if (this.closedProblems.has(problem.id)) {
      return true;
    }
    const deadline = this.deadlines.get(problem.id);
    return deadline !== undefined && deadline - this.nowTs <= 0;
  }

  private mergeProblem(problem: Problem): void {
    if (problem.limit > 0) {
      this.registerDeadline(problem);
    }
    // 截止时间变化后立刻推动一次重绘，否则已打开的答题面板要等下次计时刷新才更新。
    this.nowTs = Date.now();
    for (const existing of this.problems) {
      if (existing.id === problem.id) {
        if (existing !== problem) {
          if (existing.body.length === 0 && problem.body.length > 0) {
            existing.body = problem.body;
          }
          if (existing.cover.length === 0 && problem.cover.length > 0) {
            existing.cover = problem.cover;
          }
          if (existing.options.length === 0 && problem.options.length > 0) {
            existing.options = problem.options;
          }
          if (existing.dt <= 0 && problem.dt > 0) {
            existing.dt = problem.dt;
          }
          if (existing.limit <= 0 && problem.limit > 0) {
            existing.limit = problem.limit;
          }
          if (problem.type > 0) {
            existing.type = problem.type;
          }
        }
        return;
      }
    }
    const next: Problem[] = this.problems.slice();
    next.push(problem);
    this.problems = next;
  }

  private hasProblem(id: string): boolean {
    for (const problem of this.problems) {
      if (problem.id === id) {
        return true;
      }
    }
    return false;
  }

  private findProblem(id: string): Problem | null {
    for (const problem of this.problems) {
      if (problem.id === id) {
        return problem;
      }
    }
    const presentation = this.presentation;
    if (presentation !== null) {
      for (const slide of presentation.slides) {
        if (slide.problem !== null && slide.problem.id === id) {
          return slide.problem;
        }
      }
    }
    return null;
  }

  private findProblemCover(id: string): string {
    const presentation = this.presentation;
    if (presentation !== null) {
      for (const slide of presentation.slides) {
        if (slide.problem !== null && slide.problem.id === id) {
          return slide.cover;
        }
      }
    }
    return '';
  }

  private async load(id: string, targetPage: number = -1, force: boolean = false): Promise<void> {
    if (id.length === 0) {
      return;
    }
    const account = this.account();
    if (account === null || this.entry === null) {
      return;
    }
    const currentId = this.presentation === null ? '' : this.presentation.id;
    if (!force && id === currentId) {
      if (targetPage >= 0) {
        this.page = this.clampPage(targetPage);
      }
      return;
    }
    if (!force && this.loadingId === id) {
      if (targetPage >= 0) {
        this.pendingIndex = targetPage;
      }
      return;
    }
    this.loadingId = id;
    try {
      const result = await YktApi.shared().presentation(id, this.entry, account);
      this.applyPresentation(result, targetPage);
      Store.shared().cachePresentation(this.entry);
      this.persist(result);
    } catch (error) {
      try {
        await YktApi.shared().refreshTokens(this.entry, account);
        const retry = await YktApi.shared().presentation(id, this.entry, account);
        this.applyPresentation(retry, targetPage);
        Store.shared().cachePresentation(this.entry);
        this.persist(retry);
      } catch (retryError) {
        this.status = (retryError as Error).message;
      }
    } finally {
      if (this.loadingId === id) {
        this.loadingId = '';
      }
    }
  }

  /** 写入磁盘缓存并后台预取整份课件图片。 */
  private persist(presentation: Presentation): void {
    const context = this.context;
    if (context === null) {
      return;
    }
    CacheStore.savePresentation(context, this.lessonId, presentation).then(() => {
      CacheStore.prefetch(context, presentation);
    }).catch(() => {
    });
  }

  private applyPresentation(presentation: Presentation, index: number): void {
    const slides = presentation.slides;
    this.presentation = presentation;
    this.status = '';
    if (slides.length > 0) {
      if (index >= 0) {
        this.page = Math.min(index, slides.length - 1);
        this.pendingIndex = -1;
      } else if (this.pendingIndex >= 0) {
        this.page = Math.min(this.pendingIndex, slides.length - 1);
        this.pendingIndex = -1;
      } else if (this.page >= slides.length) {
        this.page = slides.length - 1;
      }
      if (this.page < 0) {
        this.page = 0;
      }
    }
    const collected: Problem[] = [];
    for (const slide of slides) {
      if (slide.problem !== null) {
        let exists = false;
        for (const problem of collected) {
          if (problem.id === slide.problem.id) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          collected.push(slide.problem);
        }
      }
    }
    for (const problem of this.problems) {
      let exists = false;
      for (const item of collected) {
        if (item.id === problem.id) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        collected.push(problem);
      }
    }
    this.problems = collected;
    for (const problem of collected) {
      this.registerDeadline(problem);
    }
    if (this.entry !== null) {
      this.entry.activePresentationId = presentation.id;
      this.entry.presentation = presentation;
    }
  }

  private currentSlide(): Slide | null {
    if (this.presentation === null || this.presentation.slides.length === 0) {
      return null;
    }
    const index = Math.max(0, Math.min(this.page, this.presentation.slides.length - 1));
    return this.presentation.slides[index];
  }

  private coverUrl(): string {
    const slide = this.currentSlide();
    if (slide === null) {
      return '';
    }
    return this.slideSource(slide);
  }

  private slideSource(slide: Slide): string {
    const context = this.context;
    return context === null ? slide.cover : CacheStore.localSlide(context, slide);
  }

  private problemCoverSource(problem: Problem): string {
    const context = this.context;
    if (context === null || problem.cover.length === 0) {
      return problem.cover;
    }
    const slide: Slide = { id: problem.id, index: 0, cover: problem.cover, problem: null };
    return CacheStore.localSlide(context, slide);
  }

  private slides(): Slide[] {
    return this.presentation === null ? [] : this.presentation.slides;
  }

  private pageLabel(): string {
    if (this.presentation === null) {
      return '--';
    }
    return (this.page + 1) + ' / ' + this.presentation.slides.length;
  }

  private async submit(problem: Problem): Promise<void> {
    const account = this.account();
    if (account === null || this.entry === null) {
      return;
    }
    const value = this.answers.get(problem.id) ?? '';
    if (value.length === 0) {
      promptAction.showToast({ message: '请先作答' });
      return;
    }
    this.submitting = problem.id;
    try {
      let result: AnswerResult;
      if (problem.type >= 4) {
        result = await YktApi.shared().answer(this.entry, account, problem, [], value);
      } else {
        const labels: string[] = value.split(',');
        result = await YktApi.shared().answer(this.entry, account, problem, labels, '');
      }
      promptAction.showToast({ message: result.message });
      if (result.code === 50026) {
        // 老师收题后补交通道临时失败：保留补答入口，提交按钮继续可点。
        this.markProblemClosed(problem.id);
      }
    } catch (error) {
      promptAction.showToast({ message: (error as Error).message });
    } finally {
      this.submitting = '';
    }
  }

  private async exportPdf(): Promise<void> {
    const context = this.context;
    const presentation = this.presentation;
    if (context === null || presentation === null) {
      promptAction.showToast({ message: '课件还未加载' });
      return;
    }
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    this.exportStatus = '正在导出 PDF…';
    try {
      await PdfExporter.export(context, presentation, (done: number, total: number) => {
        this.exportStatus = '正在导出 ' + done + ' / ' + total;
      });
      this.exportStatus = '';
      promptAction.showToast({ message: 'PDF 已保存' });
    } catch (error) {
      this.exportStatus = '';
      promptAction.showToast({ message: (error as Error).message });
    } finally {
      this.exporting = false;
    }
  }

  // ---------------- 长按课件页 / 工具栏：保存与分享 ----------------

  private showSlideMenu(): void {
    const slide = this.currentSlide();
    if (slide === null) {
      promptAction.showToast({ message: '还没有可用的课件页' });
      return;
    }
    ActionSheet.show({
      title: '第 ' + (this.page + 1) + ' 页',
      message: '选择操作',
      sheets: [
        { title: '保存到相册', action: () => { this.saveCurrentPage(); } },
        { title: '分享', action: () => { this.shareCurrentPage(); } }
      ]
    });
  }

  private async saveCurrentPage(): Promise<void> {
    const slide = this.currentSlide();
    const context = this.context;
    if (slide === null || context === null) {
      promptAction.showToast({ message: '还没有可用的课件页' });
      return;
    }
    if (this.saving) {
      return;
    }
    this.saving = true;
    const page = this.page + 1;
    this.showChrome();
    this.status = '正在保存第 ' + page + ' 页…';
    try {
      const result = await SlideMedia.saveToAlbum(context, slide.cover, page);
      if (result === '') {
        this.status = '';
        promptAction.showToast({ message: '已取消保存' });
      } else if (result === 'album') {
        this.status = '第 ' + page + ' 页已保存到相册';
        promptAction.showToast({ message: '已保存到相册' });
      } else {
        this.status = '第 ' + page + ' 页已保存到 ' + result;
        promptAction.showToast({ message: '无法写入相册，已保存到：' + result });
      }
    } catch (error) {
      this.status = '';
      promptAction.showToast({ message: '保存失败：' + (error as Error).message });
    } finally {
      this.saving = false;
    }
  }

  private async shareCurrentPage(): Promise<void> {
    const slide = this.currentSlide();
    const context = this.context;
    if (slide === null || context === null) {
      promptAction.showToast({ message: '还没有可用的课件页' });
      return;
    }
    if (this.saving) {
      return;
    }
    this.saving = true;
    const page = this.page + 1;
    this.showChrome();
    this.status = '正在准备分享第 ' + page + ' 页…';
    try {
      await SlideMedia.share(context, slide.cover, page);
      this.status = '第 ' + page + ' 页已准备分享';
    } catch (error) {
      this.status = '';
      promptAction.showToast({ message: '分享失败：' + (error as Error).message });
    } finally {
      this.saving = false;
    }
  }

  private toggle(problem: Problem, label: string): void {
    const current = this.answers.get(problem.id) ?? '';
    let labels: string[] = current.length === 0 ? [] : current.split(',');
    if (problem.type === 2) {
      const index = labels.indexOf(label);
      if (index >= 0) {
        labels.splice(index, 1);
      } else {
        labels.push(label);
      }
    } else {
      labels = [label];
    }
    const next: Map<string, string> = new Map();
    this.answers.forEach((value: string, key: string) => {
      next.set(key, value);
    });
    next.set(problem.id, labels.join(','));
    this.answers = next;
  }

  private setText(problem: Problem, text: string): void {
    const next: Map<string, string> = new Map();
    this.answers.forEach((value: string, key: string) => {
      next.set(key, value);
    });
    next.set(problem.id, text);
    this.answers = next;
  }

  private typeName(problem: Problem): string {
    if (problem.type === 2) {
      return '多选题';
    }
    if (problem.type === 3) {
      return '投票';
    }
    if (problem.type === 4) {
      return '填空题';
    }
    if (problem.type === 5) {
      return '主观题';
    }
    return '单选题';
  }

  private hasOptionText(problem: Problem): boolean {
    for (const option of problem.options) {
      if (option.text !== undefined && option.text !== null && option.text.trim().length > 0) {
        return true;
      }
    }
    return false;
  }

  private displayOptions(problem: Problem): ProblemOption[] {
    // 接口给了选项槽位（即使没有文字、选项印在图片里），也按实际数量与标签展示，
    // 不能无视真实选项数直接补成 A-F 六个。
    if (problem.options.length > 0) {
      if (this.hasOptionText(problem)) {
        return problem.options;
      }
      const actual: ProblemOption[] = [];
      for (let i = 0; i < problem.options.length; i++) {
        const option = problem.options[i];
        const fallbackLabel = String.fromCharCode(65 + i);
        const label = option.label.trim().length > 0 ? option.label : fallbackLabel;
        actual.push({ label: label, text: label });
      }
      return actual;
    }
    if (problem.type >= 4) {
      return [];
    }
    // 接口连选项槽位都没给时才兜底，默认按常见四选项 A-D。
    const labels: string[] = ['A', 'B', 'C', 'D'];
    const result: ProblemOption[] = [];
    for (const label of labels) {
      result.push({ label: label, text: label });
    }
    return result;
  }

  /** 把题干富文本转成纯文本；避免畸形 HTML 影响 AI 请求。 */
  private plainText(html: string, limit: number): string {
    if (html === undefined || html === null || html.trim().length === 0) {
      return '';
    }
    let value = html.length > limit ? html.substring(0, limit) : html;
    value = value.replace(/<[^>]*>/g, ' ');
    value = value.replace(/&nbsp;/g, ' ');
    value = value.replace(/&lt;/g, '<');
    value = value.replace(/&gt;/g, '>');
    value = value.replace(/&quot;/g, '"');
    value = value.replace(/&#39;/g, "'");
    value = value.replace(/&amp;/g, '&');
    return value.replace(/\s+/g, ' ').trim();
  }

  /** 用云端 AI 给出推荐答案并回填；结果仅供参考。 */
  private async askAi(problem: Problem): Promise<void> {
    const account = this.account();
    if (account === null || this.entry === null) {
      promptAction.showToast({ message: '请先进入课堂' });
      return;
    }
    if (!await CloudClient.shared().consentAgreed(account.uid)
      || !await CloudClient.shared().registered(account.uid)) {
      promptAction.showToast({ message: '请先在设置开启云端共享' });
      return;
    }
    if (this.aiBusy.length > 0) {
      return;
    }
    this.aiBusy = problem.id;
    try {
      const options: string[] = [];
      for (const option of problem.options) {
        options.push(this.plainText(option.text, 300));
      }
      const question = this.plainText(problem.body, 4000);
      // 题干为空，或选择题的选项只印在图片里时，直接把整页图片交给搜题酱。
      const imageQuestion = question.trim().length === 0
        || (!(problem.type >= 4) && !this.hasOptionText(problem));
      let image = '';
      if (imageQuestion && problem.cover.length > 0) {
        try {
          const bytes = await SlideMedia.slideBytes(this.context, problem.cover);
          image = await SlideMedia.toDataUrl(bytes);
        } catch (error) {
          hilog.warn(0x0000, 'Hyacinthus', 'ai image failed: %{public}s', (error as Error).message);
        }
      }
      const answer = await CloudClient.shared().aiAnswer(account.uid, question, options,
        this.typeName(problem), image, this.entry.lessonId);
      this.applyAi(problem, answer);
    } catch (error) {
      promptAction.showToast({ message: (error as Error).message });
    } finally {
      this.aiBusy = '';
    }
  }

  private applyAi(problem: Problem, answer: AiAnswer): void {
    const choice = answer.choice.trim().toUpperCase();
    if (problem.type >= 4) {
      if (answer.text.length > 0) {
        this.setText(problem, answer.text.trim());
      }
    } else {
      const picks: string[] = [];
      if (choice.length > 0) {
        picks.push(choice);
      }
      if (problem.type === 2) {
        for (const alt of answer.alternatives) {
          const label = alt.trim().toUpperCase();
          if (label.length > 0 && picks.indexOf(label) < 0) {
            picks.push(label);
          }
        }
      }
      if (picks.length > 0) {
        const next: Map<string, string> = new Map();
        this.answers.forEach((value: string, key: string) => {
          next.set(key, value);
        });
        next.set(problem.id, picks.join(','));
        this.answers = next;
      }
    }
    const message = answer.explain.length > 0 ? answer.explain : 'AI 没有返回解析。';
    promptAction.showDialog({
      title: 'AI 辅助 · 仅供参考',
      message: message,
      buttons: [{ text: '知道了', color: '#5B3FD9' }]
    });
  }

  @Builder
  ProblemCard(problem: Problem) {
    Column({ space: 8 }) {
      Row() {
        Text(this.typeName(problem))
          .fontSize(12).fontColor('#5B3FD9')
        Blank()
        Text(this.countdown(problem))
          .fontSize(12)
          .fontColor(this.countdownWarning(problem) ? '#C62828' : '#5B3FD9')
      }
      .width('100%')
      Text(problem.body.trim().length > 0 ? problem.body : '（题干为图片，请参考课件）')
        .fontSize(15)
        .width('100%')
      if (problem.cover.length > 0 && problem.body.trim().length === 0) {
        Image(this.problemCoverSource(problem)).width('100%').height(140).objectFit(ImageFit.Contain)
      }
      if (problem.type >= 4) {
        TextInput({ placeholder: '请输入答案', text: this.answers.get(problem.id) ?? '' })
          .height(40)
          .onChange((value: string) => {
            this.setText(problem, value);
          })
      } else {
        if (!this.hasOptionText(problem)) {
          Text('选项在图片中，请按图片选择对应字母')
            .fontSize(12).fontColor('#888888').width('100%')
        }
        ForEach(this.displayOptions(problem), (option: ProblemOption) => {
          Row({ space: 8 }) {
            Text(option.label)
              .fontSize(13)
              .fontColor('#5B3FD9')
              .width(22)
            Text(option.text).fontSize(14).layoutWeight(1)
            if ((this.answers.get(problem.id) ?? '').split(',').indexOf(option.label) >= 0) {
              Text('✓').fontSize(16).fontColor('#5B3FD9')
            }
          }
          .padding(10)
          .width('100%')
          .backgroundColor('#F5F5F7')
          .borderRadius(10)
          .onClick(() => {
            this.toggle(problem, option.label);
          })
        }, (option: ProblemOption) => option.label)
      }
      Row({ space: 8 }) {
        Button(this.aiBusy === problem.id ? 'AI 作答中…' : 'AI辅助')
          .height(36)
          .fontSize(14)
          .layoutWeight(1)
          .backgroundColor('#EDE8FB')
          .fontColor('#5B3FD9')
          .enabled(this.aiBusy.length === 0 && this.submitting !== problem.id)
          .onClick(() => {
            this.askAi(problem);
          })
        Button(this.submitting === problem.id ? '提交中…' : '提交')
          .height(36)
          .fontSize(14)
          .layoutWeight(1)
          .enabled(this.submitting !== problem.id)
          .onClick(() => {
            this.submit(problem);
          })
      }
      .width('100%')
    }
    .padding(14)
    .width('100%')
    .backgroundColor(Color.White)
    .borderRadius(14)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        if (this.status.length > 0) {
          Text(this.status)
            .fontSize(13)
            .fontColor(Color.White)
            .width('100%')
            .padding(10)
            .backgroundColor('#66000000')
            .opacity(this.chromeVisible ? 1 : 0)
            .animation({ duration: 200, curve: Curve.EaseOut })
            .visibility(this.chromeInteractive ? Visibility.Visible : Visibility.None)
        }

        Stack({ alignContent: Alignment.Center }) {
          if (this.currentSlide() !== null) {
            Image(this.coverUrl())
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
          } else {
            Column({ space: 8 }) {
              LoadingProgress().width(40).height(40).color(Color.White)
              Text('等待课件…').fontSize(14).fontColor(Color.White)
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            TapGesture({ count: 1 }).onAction(() => {
              this.toggleChrome();
            }),
            LongPressGesture({ repeat: false, duration: 500 }).onAction(() => {
              this.showChrome();
              this.showSlideMenu();
            }),
            PanGesture({ fingers: 1, direction: PanDirection.Horizontal, distance: 24 })
              .onActionEnd((event: GestureEvent) => {
                const dx = event.offsetX;
                const dy = event.offsetY;
                if (Math.abs(dx) < 72 || Math.abs(dx) < Math.abs(dy) * 1.5) {
                  return;
                }
                this.showChrome();
                this.pauseFollowForManual();
                // 左滑看上一页，右划看下一页（与 Android 一致）。
                if (dx < 0) {
                  this.goPage(this.page - 1);
                } else {
                  this.goPage(this.page + 1);
                }
              })
          )
        )

        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Button('上一页').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                this.pauseFollowForManual();
                this.goPage(this.page - 1);
              })
            Text(this.pageLabel())
              .fontSize(12).fontColor(Color.White).width(62).textAlign(TextAlign.Center)
            Button('下一页').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                this.pauseFollowForManual();
                this.goPage(this.page + 1);
              })
            Button(this.followTeacher ? '暂停跟随' : '跟随老师')
              .fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .backgroundColor(this.followTeacher ? '#E8E0FF' : '#5B3FD9')
              .fontColor(this.followTeacher ? '#5B3FD9' : Color.White)
              .onClick(() => {
                this.showChrome();
                this.toggleFollow();
              })
            Button('答题').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                this.showProblems = true;
              })
          }
          .width('100%')

          Row({ space: 6 }) {
            Button('全览').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                this.showOverview = true;
              })
            Button('换课').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                router.back();
              })
            Button('重连').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                this.connect();
              })
            Button(this.exporting ? '导出中…' : '导出 PDF')
              .fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .enabled(!this.exporting)
              .onClick(() => {
                this.showChrome();
                this.exportPdf();
              })
            Button('关闭').fontSize(12).height(38).layoutWeight(1)
              .padding({ left: 2, right: 2 })
              .onClick(() => {
                this.showChrome();
                router.back();
              })
          }
          .width('100%')

          if (this.exportStatus.length > 0) {
            Text(this.exportStatus).fontSize(11).fontColor(Color.White).width('100%')
              .textAlign(TextAlign.Center)
          }
        }
        .padding(8)
        .width('100%')
        .backgroundColor('#99000000')
        .opacity(this.chromeVisible ? 1 : 0)
        .animation({ duration: BAR_FADE_MS, curve: Curve.EaseOut })
        .visibility(this.chromeInteractive ? Visibility.Visible : Visibility.None)
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.showChrome();
          }
        })
        .gesture(
          LongPressGesture({ repeat: false, duration: 500 }).onAction(() => {
            this.showChrome();
            this.showSlideMenu();
          })
        )
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Black)

      if (this.showOverview) {
        Column({ space: 10 }) {
          Row() {
            Text('课件全览').fontSize(18).fontWeight(FontWeight.Bold)
            Blank()
            Button('关闭').fontSize(13).height(32).onClick(() => {
              this.showOverview = false;
              this.showChrome();
            })
          }
          .width('100%')

          Grid() {
            ForEach(this.slides(), (slide: Slide, index: number) => {
              GridItem() {
                Column({ space: 4 }) {
                  Image(this.slideSource(slide)).width('100%').height(84).objectFit(ImageFit.Cover)
                    .borderRadius(6)
                  Text((index + 1).toString()).fontSize(11).fontColor('#666666')
                }
                .onClick(() => {
                  this.pauseFollowForManual();
                  this.page = index;
                  this.showOverview = false;
                  this.showChrome();
                })
              }
            }, (slide: Slide, index: number) => slide.id + index)
          }
          .columnsTemplate('1fr 1fr 1fr')
          .columnsGap(8)
          .rowsGap(10)
          .layoutWeight(1)
          .width('100%')
        }
        .padding(16)
        .width('92%')
        .height('78%')
        .backgroundColor(Color.White)
        .borderRadius(18)
      }

      if (this.showProblems) {
        Column({ space: 10 }) {
          Row() {
            Text('随堂答题').fontSize(18).fontWeight(FontWeight.Bold)
            Blank()
            Button('关闭').fontSize(13).height(32).onClick(() => {
              this.showProblems = false;
              this.showChrome();
            })
          }
          .width('100%')

          if (this.problems.length === 0) {
            Text('本节课暂未收到题目').fontSize(13).fontColor('#888888')
          }
          List({ space: 10 }) {
            ForEach(this.problems, (problem: Problem) => {
              ListItem() {
                this.ProblemCard(problem)
              }
            }, (problem: Problem) => problem.id)
          }
          .layoutWeight(1)
          .width('100%')
        }
        .padding(16)
        .width('92%')
        .height('78%')
        .backgroundColor('#F2F2F5')
        .borderRadius(18)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}
