declare module "millennium" {
  import type { ReactNode } from "react";

  export function callable<Args extends unknown[] = [], Return = unknown>(
    route: string
  ): (...args: Args) => Promise<Return>;

  export function definePlugin(
    fn: () => {
      title?: ReactNode;
      icon?: ReactNode;
      content?: ReactNode;
      onDismount?: () => void;
    }
  ): unknown;

  export interface FieldProps {
    label?: ReactNode;
    description?: ReactNode;
    children?: ReactNode;
    bottomSeparator?: "standard" | "thick" | "none";
  }
  export function Field(props: FieldProps): JSX.Element;

  export interface ToggleFieldProps {
    label?: ReactNode;
    description?: ReactNode;
    checked: boolean;
    onChange: (checked: boolean) => void;
    disabled?: boolean;
  }
  export function ToggleField(props: ToggleFieldProps): JSX.Element;

  export interface TextFieldProps {
    label?: ReactNode;
    placeholder?: string;
    value?: string;
    onChange?: (e: React.ChangeEvent<HTMLInputElement>) => void;
  }
  export function TextField(props: TextFieldProps): JSX.Element;

  export interface DialogButtonProps
    extends React.ButtonHTMLAttributes<HTMLButtonElement> {
    children?: ReactNode;
  }
  export function DialogButton(props: DialogButtonProps): JSX.Element;

  export function ErrorBoundary(props: { children?: ReactNode }): JSX.Element;
}

interface SteamAppOverview {
  appid: number;
  display_name: string;
  app_type?: number;
  running?: boolean;
  local_per_client_data?: {
    display_status?: number;
  };
}

interface Unregisterable {
  unregister: () => void;
}

interface SteamClientAppsAPI {
  RegisterForGameActionStart?: (
    cb: (
      gameActionId: number,
      gameId: string,
      actionName: string,
      source: number
    ) => void
  ) => Unregisterable;
  RegisterForAppOverviewChange?: (cb: (apps: SteamAppOverview[]) => void) => Unregisterable;
}

interface SteamPopup {
  m_strName?: string;
  window?: Window;
  m_popup?: Window;
}

interface SteamPopupManager {
  GetExistingPopups?: () => SteamPopup[];
  AddPopupCreatedCallback?: (cb: (popup: SteamPopup) => void) => Unregisterable | (() => void);
}

declare global {
  interface Window {
    SteamClient?: {
      Apps?: SteamClientAppsAPI;
    };
    appStore?: {
      allApps?: SteamAppOverview[];
      GetAppOverviewByAppID?: (appId: number) => SteamAppOverview | undefined;
    };
    g_PopupManager?: SteamPopupManager;
    Millennium?: {
      AddWindowCreateHook?: (cb: (context: { m_strName?: string; m_popup?: Window; window?: Window }) => void) => void;
    };
  }
}

export {};
