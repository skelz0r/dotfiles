---
title: PR #<n> — <sujet> : guide de revue
kicker: <projet> — guide de revue
lang: fr
repo: <owner>/<repo>
sha: <40 caractères, tête de la branche poussée>
pr: <n>
checkout: <chemin absolu du clone ou du worktree>
---

<!--
Source unique du guide : on itère ici, jamais dans index.html.
  python3 <skill>/assets/build.py .               # sort en 1 au moindre warning
  python3 <skill>/assets/build.py . --check-urls  # avant de publier
Les commentaires HTML comme celui-ci ne sont pas publiés.
L'onglet Preuves n'est pas écrit ici : build.py le génère depuis le
commentaire pr-proof de la PR (`pr` requis), médias téléchargés dans img/proofs/.
Les onglets Spécification et Commits sont générés depuis git entre la base de
la PR et `sha` ; `base:` les force, `generated:` liste les fichiers générés du
projet (globs séparés par des virgules), listés sans diff.
-->

La [PR #<n>](pr:) fait <N> fichiers et <N> lignes, dont l'essentiel est
<généré | mécanique>. Ce guide dit ce qui a changé, où regarder et dans quel
ordre. Les liens pointent sur le commit [`<sha7>`](tree:), tête de la branche
au moment de la rédaction.

<!-- Ce que le relecteur doit lire d'abord : 1 à 6 points, du plus grave au
moins grave, chacun lié au code. critique : une erreur ici coûte de l'argent,
des données, un accès, ou passe inaperçue (job, concurrence, expiration) ;
important : logique fragile ou non couverte ; à valider : une décision ou
une supposition que le relecteur doit accepter (qui s'adapte si c'est faux).
Pas un résumé de la PR : ce qui peut être faux. -->

::: priorities
**À relire en priorité**

1. [critique]{.risk} **<ce qui peut casser>** : <pourquoi, dans quel cas>. [`<fichier>`](gh:<chemin>#L10-L20)
2. [important]{.risk} **<logique fragile>** : <ce qui la rend fragile, ce qui la couvre ou pas>. [`<fichier>`](gh:<chemin>#L10)
3. [à valider]{.risk} **<décision ou supposition>** : <alternative écartée, qui s'adapte si c'est faux>. [`<fichier>`](gh:<chemin>#L10)
:::

<!-- tab: Vue d'ensemble -->

::: callout
**En une phrase**

<Ce que la PR change, pour qui, et ce qui garantit que ça tient.>
:::

<!-- Avant / après quand la PR change un comportement : une liste par
couloir, un nœud par élément ; deux couloirs d'un même flow commencent par
des puces différentes (- puis *). -->

::: flows
::: {.flow title="avant"}
- <point d'entrée>
- <étape>
- [<ce qui sort, et pourquoi c'est faux>]{.none}
:::

::: {.flow title="cette PR"}
- <point d'entrée>
- ↓ <étiquette de flèche, facultative>
- <étape>
  - [<issue attendue>]{.ok}
  - <autre issue>
:::
:::

## Ce que la PR livre

| Surface | Ce qu'on y trouve |
| --- | --- |
| <route, écran, commande, SDK> | <ce que l'utilisateur y voit ou y obtient> |

## Ce qu'on peut survoler

<!-- Chiffres tirés du diff (git diff --numstat), pas estimés. -->

::: {.chart .stack}
**Lignes ajoutées par zone**

| Zone | Lignes |
| --- | --- |
| <zone> | <N> |
:::

| Zone | Volume | Nature |
| --- | --- | --- |
| [`<dossier généré>`](tree:<dossier>) | +<N> / −<N> | généré par `<commande>` |

<Ce qui garantit que les fichiers générés correspondent au code.> Le code
écrit à la main tient en environ <N> lignes, détaillées dans l'onglet
« Architecture ».

## Changements visibles par les utilisateurs

<!-- Quand des specs mesurent une valeur par cas (notifications envoyées,
requêtes, erreurs), la même valeur sur la branche de base et sur la PR,
relevée en exécutant les specs sur le code de base. Une ligne aux cellules
de valeur vides est un intertitre. Sans cible, retirer target. -->

::: {.chart .bars target=1}
**<Valeur mesurée>, par cas**

<D'où viennent les chiffres : quelles specs, sur quel commit.>

| Cas | <branche de base> | cette PR |
| --- | --- | --- |
| <groupe> | | |
| <cas> | <N> | <N> |
:::

| Avant | Après | Pourquoi |
| --- | --- | --- |
| <comportement> | <comportement> | <raison> |

<!-- tab: Flows -->
<!-- Seulement si la PR change un parcours sur plusieurs écrans ou canaux, ou si plusieurs points d'entrée convergent vers une même logique. Voir « Flows tab » dans references/content.md. -->

## <Parcours de l'utilisateur>

<Ce que fait l'utilisateur, en une phrase ; ce que le schéma montre.>

<!-- diagram: user_journey -->

## <Flux système>

<Les déclencheurs, l'étape commune, ce qui en sort.>

<!-- diagram: system_flow -->

<!-- tab: UX -->

<!-- Onglet facultatif : quand la PR change plusieurs parcours d'une interface.
Le guide UX (skill ux-guide) est publié dans ux/, sous le même mot de passe. -->

Une vidéo par fonctionnalité, avec ce qu'elle montre et ce qu'il faut
regarder en revue. [Ouvrir le guide UX en plein écran](ux/index.html).

<iframe class="ux-frame" src="ux/index.html" title="Guide UX"></iframe>

<!-- tab: Design -->
<!-- Seulement si la PR touche une interface. Voir references/design.md. -->

::: callout
**Fonctionnel, design à reprendre**

<Ce que la feature permet, en deux phrases.> Les écrans ci-dessous sont la
version fonctionnelle, posée sans maquette. Livrable attendu : <où le
designer dépose ses maquettes, nommé comme dans son outil>.
:::

## Le parcours

::: steps
1. **<Verbe>.** <Ce que fait l'utilisateur à cette étape.>
2. **<Verbe>.** <…>
:::

<!-- subtab: Écrans -->

Chaque écran a un identifiant stable (E1, E2…) repris partout dans le
guide : citez-le dans vos retours (« E4 : boutons mal alignés »), `#e4`
pointe directement dessus.

## <Moment du parcours>

<Ce qui se passe à ce moment, en une ou deux phrases.>

| ID | Écran | Capture |
| --- | --- | --- |
| [E1]{#e1} | **<Titre de l'écran>** · <ce qu'on y voit, ou l'état montré> | ![E1 · <Titre de l'écran>](img/<capture>.png) |

<Ce que les captures ne montrent pas : animation, vibration, état
impossible à figer.>

<!-- subtab: À redessiner -->

## À redessiner en priorité

::: cards
::: card
[<E4> · <zone>]{.where}

**<Élément>**

<Ce qui manque, et ce qu'il doit faire.>
:::
:::

## Ce que le système impose

<Composants natifs qu'on peut teinter mais pas remplacer sans coût.>

## Contraintes à garder

- **<Contrainte>.** <Pourquoi, venue du code ou d'un échec.>

<!-- subtab: Règles -->

## Règles à respecter

| Règle | Détail |
| --- | --- |
| <Taille, titre, droits…> | <La règle métier, telle que le code l'applique> |

<!-- subtab: États et textes -->

## Les états à couvrir

| # | Brique | Où | États à couvrir |
| --- | --- | --- | --- |
| 1 | <élément> | <écrans> | <repos, chargement, vide, erreur, plein, désactivé…> |

## Tous les textes affichés

| Brique | Texte |
| --- | --- |
| <élément> | « <texte exact relevé dans le code> » · « <…> » |

<!-- subtab: Tokens -->

## Les tokens de l'app

| Token | Valeur | Rôle |
| --- | --- | --- |
| [`<token>`](gh:<fichier du design system>) | <valeur> | <où il sert> |

<!-- tab: Exemple de bout en bout -->

## <Un cas réel, nommé>, de la déclaration à l'écran

<Le cas choisi et pourquoi il est représentatif.>

### 1. Ce que le code déclare

<Chaque extrait est suivi du lien vers la ligne concernée.>

```ruby
<extrait réel>
```

### 2. Ce que le système en déduit

### 3. Ce que l'utilisateur peut consulter

<!-- Dire ce qui distingue cette étape de la précédente : « ce qui peut
arriver » n'est pas « ce qui arrive ». -->

### 4. Ce que reçoit l'appelant quand ça arrive

```http
HTTP/1.1 <statut> <raison>
Content-Type: application/json
```

```json
<réponse réelle, tronquée explicitement avec "…">
```

### 5. Ce que l'écran affiche

<!-- Quand le cas traverse une interface, chaque étape qui produit ou lit un
écran montre ses captures juste après sa requête, dans une petite galerie. -->

::: gallery
::: shot
![E1 · <Ce que montre la capture>](img/<capture>.png)

**E1 · <Ce que montre la capture>**

<Le lien avec la requête ou la réponse ci-dessus.>
:::
:::

<!-- tab: Architecture -->

## 1. <Première brique>

[`<fichier>`](gh:<chemin>#L<n>-L<m>) — <son rôle en une phrase>.

<!-- tab: Spécification -->

<!-- Généré par build.py : les exemples RSpec que la PR ajoute, modifie ou
supprime, lus avec Prism. Sans spec RSpec dans le dépôt, l'onglet disparaît.
Le bloc ci-dessous reste vide, sauf pour remplacer les commandes de
lancement générées. -->

::: spec
:::

<!-- tab: Commits -->

<!-- Généré par build.py depuis git log base..sha. Écrire seulement, par
commit à signaler : son SHA court entre backticks, puis ce qu'il faut
regarder ; [survol]{.skim} pour un commit à survoler. -->

::: commits
- `<sha7>` <ce qu'il faut regarder, lié au code>
- `<sha7>` [survol]{.skim} <régénération, coquille>
:::
