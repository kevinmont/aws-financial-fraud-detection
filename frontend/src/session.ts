import { signal } from '@angular/core';
import { InMemoryWebStorage, UserManager, WebStorageStateStore, type User } from 'oidc-client-ts';
import { isLocal } from './environment';

export interface PublicConfig {
  apiBaseUrl: string;
  cognitoIssuer: string;
  cognitoDomain: string;
  cognitoClientId: string;
}

export class Session {
  readonly local = isLocal;
  readonly user = signal<User | null>(null);
  readonly issue = signal('');
  private readonly manager: UserManager | null;

  constructor(readonly config: PublicConfig) {
    this.manager = isLocal ? null : new UserManager({
      authority: config.cognitoIssuer,
      client_id: config.cognitoClientId,
      redirect_uri: `${window.location.origin}/auth/callback`,
      post_logout_redirect_uri: `${window.location.origin}/`,
      response_type: 'code',
      scope: 'openid fraud-api/access',
      automaticSilentRenew: false,
      monitorSession: false,
      loadUserInfo: false,
      userStore: new WebStorageStateStore({ store: new InMemoryWebStorage() }),
      stateStore: new WebStorageStateStore({ store: window.sessionStorage }),
    });
    this.manager?.events.addAccessTokenExpired(() => this.clearExpired());
  }

  async initialize(): Promise<void> {
    if (!this.manager || window.location.pathname !== '/auth/callback') return;
    try {
      this.user.set(await this.manager.signinRedirectCallback());
    } catch {
      this.issue.set('Sign-in could not be completed. Start a new sign-in.');
    } finally {
      window.history.replaceState(null, '', '/');
    }
  }

  canReview(): boolean {
    const groups = this.user()?.profile['cognito:groups'];
    return this.local || groups === 'analysts' || (Array.isArray(groups) && groups.includes('analysts'));
  }

  async signIn(): Promise<void> {
    try {
      this.issue.set('');
      if (this.manager) {
        await this.manager.clearStaleState();
        await this.manager.signinRedirect();
      }
    } catch {
      this.issue.set('Sign-in is temporarily unavailable.');
    }
  }

  async signOut(): Promise<void> {
    if (!this.manager) return;
    await this.manager.removeUser();
    this.user.set(null);
    const logout = new URL('/logout', this.config.cognitoDomain);
    logout.searchParams.set('client_id', this.config.cognitoClientId);
    logout.searchParams.set('logout_uri', `${window.location.origin}/`);
    window.location.assign(logout);
  }

  clearExpired(): void {
    this.user.set(null);
    this.issue.set('Your session expired. Sign in to continue.');
    void this.manager?.removeUser();
  }
}

export async function configuration(): Promise<PublicConfig> {
  if (isLocal) return { apiBaseUrl: '/api', cognitoIssuer: '', cognitoDomain: '', cognitoClientId: '' };
  const response = await fetch('/config.json', { cache: 'no-store' });
  if (!response.ok) throw new Error('The service configuration is unavailable.');
  const config: PublicConfig = await response.json();
  for (const endpoint of [config.apiBaseUrl, config.cognitoIssuer, config.cognitoDomain]) {
    const url = new URL(endpoint);
    if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) {
      throw new Error('The service configuration is invalid.');
    }
  }
  if (typeof config.cognitoClientId !== 'string' || !config.cognitoClientId) {
    throw new Error('The service configuration is invalid.');
  }
  return config;
}
