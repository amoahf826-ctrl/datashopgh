# CheapDataBundle Admin Dashboard

Reference copy of the current Admin Console layout and available controls.

## Dashboard layout

```text
┌─────────────────────┬────────────────────────────────────────────────────┐
│ CheapDataBundle     │ [☰] [Back] Page title and description [Refresh]    │
│ Admin Console       ├────────────────────────────────────────────────────┤
│                     │                                                    │
│ MAIN                │  Page content: summary cards, forms, tables,        │
│  Dashboard          │  filters, and action buttons for the selected page  │
│  Orders             │                                                    │
│  Public Updates     │                                                    │
│  Short Code & Info  │                                                    │
│  Wallet             │                                                    │
│  Agent Cashouts     │                                                    │
│  Super Agent        │                                                    │
│  Agent Prices       │                                                    │
│  Main Store Prices  │                                                    │
│  Data Plans         │                                                    │
│  MTN AFA            │                                                    │
│  Airtime            │                                                    │
│  Statistics         │                                                    │
│  Agents             │                                                    │
│  Agent requests     │                                                    │
│  Order complaints   │                                                    │
│  Debtors            │                                                    │
│  Bulk SMS           │                                                    │
│  Hubnet MTN folder  │                                                    │
│  Categories         │                                                    │
│  API Providers      │                                                    │
│  Result Checkers    │                                                    │
│  Storefront Cards   │                                                    │
│  Settings           │                                                    │
│                     │                                                    │
│ [Logout]            │                                                    │
│ Admin session       │                                                    │
└─────────────────────┴────────────────────────────────────────────────────┘
```

On a phone, the left navigation becomes a menu opened with the menu button. The header provides a Back control on inner pages, Refresh on pages that support reloading, the Admin Panel badge, and the account avatar. API Providers is marked Super Admin Panel.

## Pages and settings

### Dashboard

- Account, order, payment, wallet, and activity summary cards.
- Recent orders and customers, daily totals, and order status information.
- Shortcuts into the relevant management pages.

### Orders

- Search and review orders, including recipient, bundle, price, status, creation time, and delivery time.
- Filter the order view by date and status; refresh the order data.
- Order rows show plan details and, when available, the matching subcategory logo.
- Order deletion by a selected date range is not listed as an available control in the current page.

### Public Updates

- Create text announcements, image advertisements, or video advertisements for customer and agent dashboards.
- Set title, message/description, image or video, optional button text and link, tone, active status, start/end date, and priority.
- Edit, activate/deactivate, or delete published items.

### Short Code & Info

- Manage the saved short-code and information entries shown in the help library.

### Wallet

- Find a customer or agent account and inspect its wallet balance and transaction history.
- Post an audited manual adjustment with amount and reason.
- Filter wallet ledger/deposit records by date and search text; review top-ups, debits, references, and totals.

### Agent Cashouts

- Review cashout requests and their payout details/status, then use the available administrative status controls.
- Configure cashout rules in Settings → Agent Withdrawal Policy.

### Super Agent

- Promote an active Agent or register an existing customer as a Super Agent.
- Select a Super Agent and set per-plan overrides.
- Set General Super Agent Prices shared across Super Agents. A specific Super Agent override takes precedence; a blank value uses the existing fallback price.
- Includes data bundle and MTN AFA price groups where plans exist.

### Agent Prices

- Set the customer-facing price for each data plan available to agents.
- Plan prices are edited per plan and saved from this page.

### Main Store Prices

- Set a separate storefront price for each bundle plan.
- Prices are grouped by plan family; save a group after editing its values.

### Data Plans

- Create plans in batches by network, category, and optional subcategory.
- Each row has volume, owner cost, agent price, and active/inactive status. Add or remove rows before saving.
- Search plans and filter by network.
- Edit plan network, size, price, and storefront availability; pause/enable a plan; configure delivery API and API network type; delete a plan where permitted by linked history rules.

### MTN AFA

- Manage MTN AFA plans and related registration categories/requests using the available AFA controls.

### Airtime

- Set airtime service settings, including main storefront and default agent markups.

### Statistics

- Review financial and sales analytics across networks, bundles, profits, deposits, and withdrawals.

### Agents

- Review and manage agent accounts, agent status/type, and account details through the available controls.

### Agent requests

- Review agent applications/requests and apply the available approval or rejection controls.

### Order complaints

- Review customer order complaints and their details/status; refresh to load current records.

### Debtors

- Review agent debt/negative balances and related account information.

### Bulk SMS

- Configure the SMS sender ID and inspect provider connection status.
- Select an audience (agents, customers, date-based customers, overdraft/negative-balance agents, or custom numbers), compose a message, preview recipient count, and save a planned send time.
- Send immediately when ready and review recent campaign/provider logs.
- SMS provider credentials are configured as server-side Supabase Edge Function secrets.

### Hubnet MTN folder

- Manage the Hubnet MTN number folder using its dedicated admin tool.

### Categories

- Create, edit, activate, and deactivate categories and subcategories.
- Set names and profile pictures for categories/subcategories, including logo images used by the storefront and plan listings.

### API Providers

- Enable or disable the integrated DataHub GH and Hubnet providers.
- Choose the fallback provider for plans without an explicit assignment.
- Configure the number-verification provider separately.
- Open Data Plans to map a delivery provider and network type to each bundle plan.
- Provider credentials are kept in Supabase Edge Function secrets and are not shown in the dashboard.

### Result Checkers

- Configure BECE/WASSCE voucher provider and prices, and review voucher purchases.

### Storefront Cards

- Upload or replace the Main Storefront Airtime and BECE/WASSCE service pictures.
- Set appearance for data plan cards across networks, including image or colour options.

### Settings

- **Admin account:** first/last name, username, email, phone, and password change.
- **Maintenance control:** enable/disable a storefront notice and an agent-dashboard notice; edit each message.
- **Paystack availability:** independently enable bundle checkout and wallet top-ups; set the Paystack transaction charge percentage.
- **WhatsApp contact:** support phone number and channel invite link.
- **Agent Withdrawal Policy:** minimum gross withdrawal and business-share deduction percentage.
- **Paystack fee recovery:** review/configure fee recovery using its dedicated panel.

### Customers, Transactions, and Audit Log

These records are available as secondary admin data pages (not currently shown in the main navigation list):

- **Customers:** latest customer profile records.
- **Transactions:** latest ledger entries.
- **Audit Log:** latest administrative audit records.

## Admin session and safeguards

- Admin access is protected by database role checks.
- Forms report save/validation outcomes in the dashboard.
- Actions that depend on database migrations, provider secrets, or external payment/provider configuration also require those backend settings to be present.

This document describes the controls visible in the current application source. Some records or controls can differ by account role, available database data, and enabled backend integrations.
