import { Component, inject } from '@angular/core';
import { bootstrapApplication } from '@angular/platform-browser';
import { RouterLink, RouterLinkActive, RouterOutlet, provideRouter } from '@angular/router';
import { Session, configuration } from './session';
import { Workspace } from './workspace';

@Component({
  selector: 'fraud-app',
  imports: [RouterLink, RouterLinkActive, RouterOutlet],
  template: `
    <div class="layout">
      <aside class="sidebar">
        <a class="brand" routerLink="/" aria-label="Fraud Console home"><span class="brand-mark" aria-hidden="true">F</span>Fraud Console</a>
        @if (session.local || session.user()) {
          <nav aria-label="Workspace">
            <a routerLink="/" routerLinkActive="selected" [routerLinkActiveOptions]="{ exact: true }">New transaction</a>
            <a routerLink="/transactions" routerLinkActive="selected" [routerLinkActiveOptions]="{ exact: true }">Transaction history</a>
            @if (session.canReview()) {
              <a routerLink="/alerts" routerLinkActive="selected">Alerts</a>
            }
          </nav>
        }
      </aside>
      <main id="main">
        <header class="topbar">
          <span>Fraud operations</span>
          @if (session.local) {
            <span class="session-label"><span aria-hidden="true" class="green-dot"></span>Local analyst</span>
          } @else if (session.user()) {
            <button class="secondary" (click)="session.signOut()">Sign out</button>
          }
        </header>
        <div class="content">
          @if (session.local || session.user()) {
            <router-outlet />
          } @else {
            <section class="panel signin">
              <h1>Sign in to Fraud Console</h1>
              <p>Use your synthetic demo account to view or submit transactions.</p>
              @if (session.issue()) { <p role="alert" class="error">{{ session.issue() }}</p> }
              <button class="primary" (click)="session.signIn()">Sign in</button>
            </section>
          }
        </div>
      </main>
    </div>
  `,
})
class App {
  readonly session = inject(Session);
}

async function main(): Promise<void> {
  const session = new Session(await configuration());
  await session.initialize();
  await bootstrapApplication(App, { providers: [
    { provide: Session, useValue: session },
    provideRouter([
      { path: '', component: Workspace, data: { view: 'submit' } },
      { path: 'transactions', component: Workspace, data: { view: 'history' } },
      { path: 'transactions/:id', component: Workspace, data: { view: 'detail' } },
      { path: 'alerts', component: Workspace, data: { view: 'alerts' } },
      { path: '**', redirectTo: '' },
    ]),
  ] });
}

void main().catch(() => {
  const root = document.querySelector('fraud-app');
  if (root) root.textContent = 'Fraud Console could not start. Reload to try again.';
});
