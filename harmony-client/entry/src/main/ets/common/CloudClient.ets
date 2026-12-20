import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Account, CloudCheckin } from './Models';

const STORE_NAME: string = 'hyacinthus_cloud';

export class CloudError extends Error {
  constructor(message: string) {
    super(message);
  }
}

interface BaseEnvelope {
  code: number;
  msg?: string;
}

interface RegisterEnvelope {
  code: number;
  msg?: string;
  clientToken?: string;
}

interface CheckinEnvelope {
  code: number;
  msg?: string;
  checkin?: CheckinRow;
}

interface CheckinRow {
  ok?: boolean;
  ignored?: boolean;
  lessonId?: string;
  classroomId?: string;
  at?: number;
}

interface JobEnvelope {
  code: number;
  job?: JobRow;
}

interface JobRow {
  status?: string;
  total?: number;
  verified?: number;
  ok?: number;
  skipped?: number;
}

export interface CloudJob {
  status: string;
  total: number;
  verified: number;
  ok: number;
  skipped: number;
}

/** 云端 Cookie 健康状态：revision 用于忽略旧会话的过期提醒。 */
export interface CloudCookieHealth {
  sharing: boolean;
  cookieStatus: string;
  cookieInvalid: boolean;
  cookieInvalidAt: number;
  cookieCheckedAt: number;
  cookieUpdatedAt: number;
  cookieRevision: number;
}

interface CookieHealthEnvelope {
  code: number;
  msg?: string;
  sharing?: boolean;
  cookieStatus?: string;
  cookieInvalid?: boolean;
  cookieInvalidAt?: number;
  cookieCheckedAt?: number;
  cookieUpdatedAt?: number;
  cookieRevision?: number;
}

/** 云端 AI 的答题建议；文本题用 text，选择题用 choice + alternatives。 */
export interface AiAnswer {
  choice: string;
  alternatives: string[];
  confidence: number;
  reason: string;
  explain: string;
  text: string;
}

interface AiAnswerRow {
  choice?: string;
  alternatives?: string[];
  confidence?: number;
  reason?: string;
  explain?: string;
  text?: string;
}

interface AiEnvelope {
  code: number;
  msg?: string;
  answer?: AiAnswerRow;
}

interface QrEnvelope {
  code: number;
  jobId?: string;
}

interface ScanWindowRow {
  id?: string;
  status?: string;
  running?: boolean;
  total?: number;
  ok?: number;
  remaining?: number;
  expiresInMs?: number;
}

interface ScanEnvelope {
  code: number;
  msg?: string;
  jobId?: string;
  session?: ScanWindowRow;
}

/** 30 秒扫码中继窗口：一个人扫码后保持 30 秒，每次二维码刷新都用新码补签。 */
export interface CloudScanWindow {
  sessionId: string;
  status: string;
  running: boolean;
  total: number;
  ok: number;
  remaining: number;
  expiresInMs: number;
}

/** 构建时注入的云端地址（rawfile/cloud.json，不入库）。 */
interface CloudConfigFile {
  domain?: string;
  fallback?: string;
}

/** 自建云端：授权、会话池、动态码 fan-out 与代签结果。 */
export class CloudClient {
  private static instance: CloudClient | null = null;
  private data: preferences.Preferences | null = null;
  private domain: string = '';
  private fallbackBase: string = '';
  private builtinLoaded: boolean = false;

  static shared(): CloudClient {
    if (CloudClient.instance === null) {
      CloudClient.instance = new CloudClient();
    }
    return CloudClient.instance;
  }

  async init(context: common.Context): Promise<void> {
    if (this.data === null) {
      this.data = await preferences.getPreferences(context, STORE_NAME);
    }
    if (this.builtinLoaded) {
      return;
    }
    this.builtinLoaded = true;
    // 云端地址不写死在源码里：由 rawfile/cloud.json 注入，缺失时仅在设置里手动填写后可用。
    try {
      const bytes = context.resourceManager.getRawFileContentSync('cloud.json');
      const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const config = JSON.parse(text) as CloudConfigFile;
      this.domain = config.domain !== undefined ? config.domain : '';
      this.fallbackBase = config.fallback !== undefined ? config.fallback : '';
    } catch (error) {
      this.domain = '';
      this.fallbackBase = '';
    }
    hilog.info(0x0000, 'Hyacinthus', 'cloud config builtin=%{public}d',
      this.domain.length > 0 || this.fallbackBase.length > 0 ? 1 : 0);
  }

  private async value(key: string, fallback: string): Promise<string> {
    if (this.data === null) {
      return fallback;
    }
    return await this.data.get(key, fallback) as string;
  }

  private async put(key: string, value: string): Promise<void> {
    if (this.data === null) {
      return;
    }
    await this.data.put(key, value);
    await this.data.flush();
  }

  // ---------- 授权 ----------

  async consent(uid: string): Promise<number> {
    return parseInt(await this.value('consent:' + uid, '0'));
  }

  async consentAgreed(uid: string): Promise<boolean> {
    return await this.consent(uid) === 1;
  }

  async consentDecided(uid: string): Promise<boolean> {
    return await this.consent(uid) !== 0;
  }

  async setConsent(uid: string, agree: boolean): Promise<void> {
    await this.put('consent:' + uid, agree ? '1' : '2');
  }

  async token(uid: string): Promise<string> {
    return await this.value('token:' + uid, '');
  }

  async registered(uid: string): Promise<boolean> {
    return (await this.token(uid)).length > 0;
  }

  async revoke(uid: string): Promise<void> {
    await this.put('consent:' + uid, '2');
    await this.put('token:' + uid, '');
  }

  /** 撤回共享：删除服务端会话、课堂池与 AI 权限。 */
  async revokeServer(uid: string): Promise<void> {
    if (!await this.registered(uid)) {
      return;
    }
    const body: Record<string, Object> = {};
    try {
      await this.request('/api/me/revoke', http.RequestMethod.POST, await this.token(uid), body);
    } catch (error) {
      // 离线时至少清掉本机令牌
    }
  }

  /** 上报课堂结束，服务端收回该课堂所有扫码用户的 AI 权限。 */
  async reportLessonEnd(uid: string, lessonId: string): Promise<void> {
    if (!await this.registered(uid) || lessonId.length === 0) {
      return;
    }
    const body: Record<string, Object> = { 'lessonId': lessonId };
    try {
      await this.request('/api/lessons/end', http.RequestMethod.POST, await this.token(uid), body);
    } catch (error) {
      // 离线时由服务端定时回收
    }
  }

  async aiAuto(uid: string): Promise<boolean> {
    return await this.value('ai:' + uid, 'false') === 'true';
  }

  async setAiAuto(uid: string, enabled: boolean): Promise<void> {
    await this.put('ai:' + uid, enabled ? 'true' : 'false');
    try {
      await this.setAutoAnswer(uid, enabled);
    } catch (error) {
      // 网络恢复后下次切换会再同步
    }
  }

  // ---------- 地址 ----------

  /** 规范化并校验云端地址：仅接受带主机名的 http/https 地址。 */
  private normalizeBase(value: string): string {
    let url = value.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.length === 0 || /[\s]/.test(url)) {
      return '';
    }
    if (!/^https?:\/\/[^\/]+(\/.*)?$/i.test(url)) {
      return '';
    }
    return url;
  }

  private async customBase(): Promise<string> {
    return this.normalizeBase(await this.value('base', ''));
  }

  async setCustomBase(base: string): Promise<void> {
    await this.put('base', this.normalizeBase(base));
    await this.put('preferred', '0');
  }

  async configured(): Promise<boolean> {
    return (await this.bases()).length > 0;
  }

  private async bases(): Promise<string[]> {
    const custom = await this.customBase();
    if (custom.length > 0) {
      return [custom];
    }
    const preferred = await this.value('preferred', '0');
    const order: string[] = preferred === '1'
      ? [this.fallbackBase, this.domain]
      : [this.domain, this.fallbackBase];
    return order.map((item: string) => this.normalizeBase(item))
      .filter((item: string) => item.length > 0);
  }

  // ---------- 会话 ----------

  async syncSession(account: Account, classroomIds: string[]): Promise<void> {
    if (!await this.consentAgreed(account.uid)) {
      return;
    }
    const body: Record<string, Object> = {
      'userId': account.uid,
      'name': account.name,
      'cookie': account.cookie,
      'classroomIds': classroomIds
    };
    const root = await this.request('/api/users/self-register', http.RequestMethod.POST,
      await this.token(account.uid), body) as RegisterEnvelope;
    if (root.clientToken !== undefined && root.clientToken.length > 0) {
      await this.put('token:' + account.uid, root.clientToken);
    }
  }

  async syncClassrooms(uid: string, classroomIds: string[]): Promise<void> {
    if (!await this.registered(uid) || classroomIds.length === 0) {
      return;
    }
    const body: Record<string, Object> = { 'classroomIds': classroomIds };
    await this.request('/api/me/classrooms', http.RequestMethod.POST,
      await this.token(uid), body);
  }

  private async setAutoAnswer(uid: string, enabled: boolean): Promise<void> {
    if (!await this.registered(uid)) {
      return;
    }
    const body: Record<string, Object> = { 'autoAnswer': enabled };
    await this.request('/api/me/prefs', http.RequestMethod.POST, await this.token(uid), body);
  }

  async postQr(uid: string, classroomId: string, qrContent: string): Promise<string> {
    // 扫码者本机账号没注册也要触发云端 fan-out：/api/qr 由服务端按课堂池派发，
    // 不依赖扫码者令牌。否则本机同步失败时会退化成「只签自己」。
    const body: Record<string, Object> = {
      'classroomId': classroomId,
      'qrContent': qrContent
    };
    const root = await this.request('/api/qr', http.RequestMethod.POST,
      await this.token(uid), body, 30000) as QrEnvelope;
    if (root.jobId === undefined || root.jobId.length === 0) {
      throw new CloudError('服务端没有返回任务号');
    }
    return root.jobId;
  }

  /** 第一次扫码：开窗并把首张二维码交给云端代签。 */
  async startScanWindow(uid: string, classroomId: string, poolId: string,
    qrContent: string): Promise<CloudScanWindow> {
    const body: Record<string, Object> = {
      'classroomId': classroomId,
      'qrContent': qrContent
    };
    if (poolId.trim().length > 0) {
      body['poolId'] = poolId.trim();
    }
    const root = await this.request('/api/scan-session', http.RequestMethod.POST,
      await this.token(uid), body, 30000) as ScanEnvelope;
    return this.windowFrom(root, '');
  }

  /** 主动关闭扫码窗口，不再继续为签不上的账号消耗二维码轮次。 */
  async closeScanWindow(uid: string, sessionId: string): Promise<void> {
    if (sessionId.length === 0) {
      return;
    }
    const body: Record<string, Object> = {};
    try {
      await this.request('/api/scan-session/' + sessionId + '/close', http.RequestMethod.POST,
        await this.token(uid), body, 10000);
    } catch (error) {
      // 已过期或网络失败都不影响本地收尾
    }
  }

  /** 后续扫码：同一窗口内用新二维码继续给未签到的账号补签。 */
  async pushScanWindow(uid: string, sessionId: string, qrContent: string): Promise<CloudScanWindow> {
    const body: Record<string, Object> = { 'qrContent': qrContent };
    const root = await this.request('/api/scan-session/' + sessionId + '/qr', http.RequestMethod.POST,
      await this.token(uid), body, 30000) as ScanEnvelope;
    return this.windowFrom(root, sessionId);
  }

  async scanWindow(uid: string, sessionId: string): Promise<CloudScanWindow> {
    const root = await this.request('/api/scan-session/' + sessionId, http.RequestMethod.GET,
      await this.token(uid)) as ScanEnvelope;
    return this.windowFrom(root, sessionId);
  }

  private windowFrom(root: ScanEnvelope, fallbackId: string): CloudScanWindow {
    const row = root.session;
    if (row === undefined) {
      throw new CloudError('服务端没有返回扫码窗口');
    }
    const id = row.id !== undefined ? row.id : '';
    const result: CloudScanWindow = {
      sessionId: id.length > 0 ? id : fallbackId,
      status: row.status !== undefined ? row.status : '',
      running: row.running === true,
      total: row.total !== undefined ? row.total : 0,
      ok: row.ok !== undefined ? row.ok : 0,
      remaining: row.remaining !== undefined ? row.remaining : 0,
      expiresInMs: row.expiresInMs !== undefined ? row.expiresInMs : 0
    };
    return result;
  }

  async jobStatus(uid: string, jobId: string): Promise<CloudJob> {
    const root = await this.request('/api/jobs/' + jobId, http.RequestMethod.GET,
      await this.token(uid)) as JobEnvelope;
    const row = root.job;
    const result: CloudJob = {
      status: '',
      total: 0,
      verified: 0,
      ok: 0,
      skipped: 0
    };
    if (row !== undefined) {
      result.status = row.status !== undefined ? row.status : '';
      result.total = row.total !== undefined ? row.total : 0;
      result.verified = row.verified !== undefined ? row.verified : 0;
      result.ok = row.ok !== undefined ? row.ok : 0;
      result.skipped = row.skipped !== undefined ? row.skipped : 0;
    }
    return result;
  }

  /** 云端 AI 答题建议：题干 + 选项（或题干图片），返回推荐选项与解析。 */
  async aiAnswer(uid: string, question: string, options: string[], questionType: string,
    image: string, lessonId: string): Promise<AiAnswer> {
    if (!await this.registered(uid)) {
      throw new CloudError('尚未开启云端共享');
    }
    const body: Record<string, Object> = {
      'mode': 'answer',
      'question': question,
      'questionType': questionType,
      'blankNum': 1,
      'lessonId': lessonId,
      'options': options
    };
    if (image.length > 0) {
      body['image'] = image;
    }
    const root = await this.request('/api/ai/chat', http.RequestMethod.POST,
      await this.token(uid), body, 120000) as AiEnvelope;
    const row = root.answer;
    const result: AiAnswer = {
      choice: '', alternatives: [], confidence: 0, reason: '', explain: '', text: ''
    };
    if (row === undefined) {
      return result;
    }
    result.choice = row.choice !== undefined ? row.choice : '';
    result.alternatives = row.alternatives !== undefined ? row.alternatives : [];
    result.confidence = row.confidence !== undefined ? row.confidence : 0;
    result.reason = row.reason !== undefined ? row.reason : '';
    result.explain = row.explain !== undefined ? row.explain : '';
    result.text = row.text !== undefined ? row.text : '';
    return result;
  }

  /** 云端 Cookie 健康状态：查询本机共享账号是否被移出签到池。 */
  async cookieHealth(uid: string): Promise<CloudCookieHealth> {
    const root = await this.request('/api/me/status', http.RequestMethod.GET,
      await this.token(uid), null, 12000) as CookieHealthEnvelope;
    const result: CloudCookieHealth = {
      sharing: root.sharing === true,
      cookieStatus: root.cookieStatus !== undefined ? root.cookieStatus : 'unknown',
      cookieInvalid: root.cookieInvalid === true,
      cookieInvalidAt: root.cookieInvalidAt !== undefined ? root.cookieInvalidAt : 0,
      cookieCheckedAt: root.cookieCheckedAt !== undefined ? root.cookieCheckedAt : 0,
      cookieUpdatedAt: root.cookieUpdatedAt !== undefined ? root.cookieUpdatedAt : 0,
      cookieRevision: root.cookieRevision !== undefined ? root.cookieRevision : 0
    };
    return result;
  }

  async lastCheckin(uid: string): Promise<CloudCheckin | null> {
    const root = await this.request('/api/me/checkin', http.RequestMethod.GET,
      await this.token(uid)) as CheckinEnvelope;
    if (root.checkin === undefined) {
      return null;
    }
    const row = root.checkin;
    const result: CloudCheckin = {
      ok: row.ok === true,
      ignored: row.ignored === true,
      lessonId: row.lessonId !== undefined ? row.lessonId : '',
      classroomId: row.classroomId !== undefined ? row.classroomId : '',
      at: row.at !== undefined ? row.at : 0
    };
    return result;
  }

  // ---------- 网络 ----------

  private async request(path: string, method: http.RequestMethod, token: string,
    body: Record<string, Object> | null = null, timeout: number = 20000): Promise<Object> {
    let lastError: Error | null = null;
    const bases = await this.bases();
    if (bases.length === 0) {
      throw new CloudError('未配置云端服务地址');
    }
    for (const base of bases) {
      const client = http.createHttp();
      try {
        const header: Record<string, string> = {
          'Accept': 'application/json'
        };
        if (token.length > 0) {
          header['X-Client-Token'] = token;
        }
        let payload = '';
        if (body !== null) {
          header['Content-Type'] = 'application/json';
          payload = JSON.stringify(body);
        }
        const options: http.HttpRequestOptions = {
          method: method,
          header: header,
          extraData: payload,
          connectTimeout: 8000,
          readTimeout: timeout,
          expectDataType: http.HttpDataType.STRING
        };
        const response = await client.request(base + path, options);
        const text = typeof response.result === 'string' ? response.result as string : '';
        const root = JSON.parse(text) as BaseEnvelope;
        hilog.info(0x0000, 'Hyacinthus', 'cloud %{public}s %{public}s http=%{public}d code=%{public}d',
          method, path, response.responseCode, root.code);
        if (response.responseCode >= 400 || root.code !== 0) {
          const message = root.msg !== undefined && root.msg.length > 0 ? root.msg : '请求失败';
          throw new CloudError(message);
        }
        return root;
      } catch (error) {
        if (error instanceof CloudError) {
          throw error;
        }
        hilog.warn(0x0000, 'Hyacinthus', 'cloud %{public}s %{public}s failed at %{public}s: %{public}s',
          method, path, base, (error as Error).message);
        lastError = error as Error;
      } finally {
        client.destroy();
      }
    }
    throw lastError !== null ? lastError : new CloudError('网络不可用');
  }
}
