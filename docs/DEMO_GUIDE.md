# Scenariusz demonstracji T5-15

Pokaz przechodzi od izolacji środowisk do monitoringu i promocji artefaktu. Wszystkie polecenia PowerShell uruchamiaj z głównego katalogu repozytorium.

## Przygotowanie

- Upewnij się, że AWS CLI używa profilu `dev-profile` i regionu `eu-north-1`.
- Nie uruchamiaj `terraform apply` ani `terraform destroy` podczas prezentacji.
- Zatrzymaj testy, jeśli wynik zawiera `FAIL`, `TEST ERROR` lub nieoczekiwaną zgodę.

## 1. Pokaż zasoby i panel

Pokaż trzy buckety w S3 i ich tag `Environment`, blokadę publicznego dostępu oraz domyślne szyfrowanie SSE-KMS. Następnie uruchom lokalny panel:

```powershell
python backend/server.py
```

Otwórz `http://127.0.0.1:8000`. Panel wykonuje odczyty; nie zmienia konfiguracji AWS.

## 2. Pokaż izolację S3 i test permission boundary

W nowym oknie PowerShell uruchom:

```powershell
.\scripts\test-isolation.ps1
.\scripts\test-permission-boundary.ps1
```

Oczekiwane wyniki:

- każda rola może sprawdzić własny bucket i odczytać metadane obiektu wydania;
- próby wobec pozostałych środowisk są odrzucone;
- dodatkowa symulowana zgoda na `s3:DeleteObject` daje `allowed`, a aktualna permission boundary ogranicza wynik do `implicitDeny`.

Oba testy są tylko odczytowe. Nie zapisują ani nie usuwają obiektów i nie zmieniają dashboardów.

## 3. Pokaż separację kluczy KMS

Uruchom:

```powershell
.\scripts\test-kms-access.ps1
```

Każda rola powinna użyć własnego klucza, a dostęp do kluczy pozostałych środowisk powinien zostać odrzucony. Test wykonuje operacje kryptograficzne i może wygenerować zdarzenia audytowe oraz alarm odmowy KMS; nie zmienia konfiguracji kluczy.

## 4. Pokaż monitoring

W konsoli AWS otwórz CloudWatch → Dashboards i pokaż:

- `environment-control-center-dev`
- `environment-control-center-stage`
- `environment-control-center-prod`

Alarmy i szczegóły zdarzeń znajdziesz w CloudWatch → Alarms oraz w grupach logów projektu. Jeśli chcesz pokazać przejście alarmów przez `ALARM` do `OK`, uruchom:

```powershell
.\scripts\test-monitoring.ps1 -Run
```

Ten test wysyła syntetyczne metryki do CloudWatch. Nie zmienia zasobów S3/IAM/KMS, ale zostawia syntetyczne punkty w historii wykresów.

## 5. Pokaż pipeline DevSecOps

W GitHub otwórz Actions i wybierz udane uruchomienie promocji, np. [run 46292833476](https://github.com/Buczu571/environment-control-center/actions/runs/46292833476). Pokaż kolejność jobów:

1. build, formatowanie, walidacja i skan bezpieczeństwa;
2. publikacja jednego artefaktu do `dev`;
3. akceptacja i promocja tego samego artefaktu do `stage`;
4. akceptacja i promocja do `prod`.

Każde uruchomienie przechowuje paczkę pod kluczem zawierającym commit i identyfikator runu. Powtórne uruchomienie workflow publikuje nową wersję obiektu w S3.

## Zakończenie

Podsumuj, że role ograniczają dostęp przez tag środowiska i permission boundary, każdy bucket szyfruje nowe obiekty własnym kluczem KMS, a monitoring rejestruje zdarzenia zarządzania i zmiany zabezpieczeń. Wspomnij, że backend Terraform jest lokalny, a panel działa lokalnie, nie w AWS.
